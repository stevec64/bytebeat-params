#include "param_search.h"
#include "formula_utils.h"
#include "param_sweep.h"
#include "spectral_distance.h"
#include "neural_scorer.h"
#include "live_dashboard.h"
#include <cuda_runtime.h>
#include <cstdio>
#include <cstring>
#include <cstdlib>
#include <cmath>
#include <algorithm>

//=============================================================================
// Find Candidate Positions for Parameterization
//=============================================================================

std::vector<int> find_candidate_positions(const Formula& f, bool includeT) {
    std::vector<int> candidates;

    for (int i = 0; i < f.length; i++) {
        int token = f.tokens[i];
        int type = GET_TOKEN_TYPE(token);
        int data = GET_TOKEN_DATA(token);

        if (type == TOKEN_VALUE) {
            if (data == VALUE_T) {
                if (includeT) candidates.push_back(i);
            } else if (data == VALUE_A || data == VALUE_B) {
                // Already parameterized — skip
            } else {
                candidates.push_back(i);
            }
        }
    }

    return candidates;
}

//=============================================================================
// Auto-Detect Parameter Range Based on Operator Context
//=============================================================================

void auto_detect_range(const Formula& f, int tokenIndex, int& rangeMin, int& rangeMax) {
    int data = GET_TOKEN_DATA(f.tokens[tokenIndex]);
    bool isT = (data == VALUE_T);
    int value = isT ? 0 : resolve_constant_host(data);

    // Walk the RPN to find which operator consumes this value
    int stackPositions[MAX_STACK_DEPTH];
    int sp = 0;
    int consumingOp = -1;
    bool isRightOperand = false;

    for (int i = 0; i < f.length; i++) {
        int tok = f.tokens[i];
        int type = GET_TOKEN_TYPE(tok);
        int opData = GET_TOKEN_DATA(tok);

        if (type == TOKEN_VALUE) {
            if (sp < MAX_STACK_DEPTH) stackPositions[sp++] = i;
        } else if (type == TOKEN_OPERATOR) {
            if (opData >= OP_NEG) {
                if (sp >= 1 && stackPositions[sp - 1] == tokenIndex) {
                    consumingOp = opData;
                    isRightOperand = false;
                }
                if (sp >= 1) stackPositions[sp - 1] = i;
            } else {
                if (sp >= 2) {
                    if (stackPositions[sp - 1] == tokenIndex) {
                        consumingOp = opData;
                        isRightOperand = true;
                    } else if (stackPositions[sp - 2] == tokenIndex) {
                        consumingOp = opData;
                        isRightOperand = false;
                    }
                    sp--;
                    stackPositions[sp - 1] = i;
                }
            }
            if (consumingOp >= 0) break;
        }
    }

    rangeMin = 0;
    rangeMax = 255;

    if (isT) {
        rangeMin = 0;
        rangeMax = 65535;
        return;
    }

    if (consumingOp >= 0 && isRightOperand) {
        switch (consumingOp) {
            case OP_SHR: case OP_SHL:
                rangeMin = 0; rangeMax = 31; return;
            case OP_MOD: case OP_DIV:
                rangeMin = 1; rangeMax = 255; return;
            default: break;
        }
    }

    if (value >= 1 && value <= 31) {
        rangeMin = 1; rangeMax = 31;
    } else if (value >= 32 && value <= 255) {
        rangeMin = 1; rangeMax = 255;
    } else if (value > 255) {
        rangeMin = value / 4;
        rangeMax = value * 4;
        if (rangeMax > 65535) rangeMax = 65535;
    }
}

//=============================================================================
// Enumerate Parameterizations
//=============================================================================

std::vector<ParamConfig> enumerate_parameterizations(
    const Formula& f,
    const std::vector<int>& candidates,
    int maxParams
) {
    std::vector<ParamConfig> configs;
    int n = (int)candidates.size();

    // 1-parameter configs (only when maxParams == 1)
    if (maxParams < 2) {
        for (int i = 0; i < n; i++) {
            ParamConfig cfg;
            cfg.formula = f;
            cfg.numSlots = 1;

            int idx = candidates[i];
            int origData = GET_TOKEN_DATA(f.tokens[idx]);
            int origValue = (origData == VALUE_T) ? 0 : resolve_constant_host(origData);

            cfg.slots[0].tokenIndex = idx;
            cfg.slots[0].originalValue = origValue;
            cfg.slots[0].name = 'a';
            auto_detect_range(f, idx, cfg.slots[0].rangeMin, cfg.slots[0].rangeMax);

            cfg.formula.tokens[idx] = MAKE_A_TOKEN();
            memset(&cfg.slots[1], 0, sizeof(ParamSlot));

            configs.push_back(cfg);
        }
    }

    // 2-parameter configs
    if (maxParams >= 2 && n >= 2) {
        for (int i = 0; i < n; i++) {
            for (int j = i + 1; j < n; j++) {
                ParamConfig cfg;
                cfg.formula = f;
                cfg.numSlots = 2;

                int idxA = candidates[i];
                int origDataA = GET_TOKEN_DATA(f.tokens[idxA]);
                cfg.slots[0].tokenIndex = idxA;
                cfg.slots[0].originalValue = (origDataA == VALUE_T) ? 0 : resolve_constant_host(origDataA);
                cfg.slots[0].name = 'a';
                auto_detect_range(f, idxA, cfg.slots[0].rangeMin, cfg.slots[0].rangeMax);

                int idxB = candidates[j];
                int origDataB = GET_TOKEN_DATA(f.tokens[idxB]);
                cfg.slots[1].tokenIndex = idxB;
                cfg.slots[1].originalValue = (origDataB == VALUE_T) ? 0 : resolve_constant_host(origDataB);
                cfg.slots[1].name = 'b';
                auto_detect_range(f, idxB, cfg.slots[1].rangeMin, cfg.slots[1].rangeMax);

                cfg.formula.tokens[idxA] = MAKE_A_TOKEN();
                cfg.formula.tokens[idxB] = MAKE_B_TOKEN();

                configs.push_back(cfg);
            }
        }
    }

    return configs;
}

//=============================================================================
// Scoring: Smoothness along one axis
//=============================================================================

static float compute_axis_smoothness(
    SweepBuffers* sweep,
    const ParamConfig& cfg,
    int axisIdx,            // 0=A, 1=B
    int numSteps,
    int samplesPerFormula,
    float& outMaxCliff
) {
    int rangeMin = cfg.slots[axisIdx].rangeMin;
    int rangeMax = cfg.slots[axisIdx].rangeMax;

    // For 1-param configs sweeping A with no B, use 0 for other axis
    int otherValue = 0;
    if (cfg.numSlots == 2) {
        int otherIdx = 1 - axisIdx;
        otherValue = (cfg.slots[otherIdx].rangeMin + cfg.slots[otherIdx].rangeMax) / 2;
    }

    // Clamp steps to range
    int rangeSize = rangeMax - rangeMin + 1;
    if (numSteps > rangeSize) numSteps = rangeSize;
    if (numSteps < 2) {
        outMaxCliff = 0.0f;
        return 1.0f;
    }

    // Generate 1D sweep params
    int* paramA = (int*)malloc(numSteps * sizeof(int));
    int* paramB = (int*)malloc(numSteps * sizeof(int));
    bool sweepA = (axisIdx == 0);
    sweep_generate_1d(paramA, paramB, numSteps, rangeMin, rangeMax, otherValue, sweepA);

    // Run sweep
    sweep_run(sweep, cfg.formula, paramA, paramB, numSteps);
    cudaDeviceSynchronize();

    // Compute mel spectrograms
    params::mel_init(numSteps, samplesPerFormula);
    float* d_mels;
    cudaMalloc(&d_mels, (size_t)numSteps * params::MEL_FLOATS_PER_SAMPLE * sizeof(float));
    params::audio_to_mel(sweep->d_audio, d_mels, numSteps, samplesPerFormula);
    cudaDeviceSynchronize();

    // Compute adjacent distances
    float* d_distances;
    cudaMalloc(&d_distances, (numSteps - 1) * sizeof(float));
    params::mel_adjacent_distances(d_mels, d_distances, numSteps);
    cudaDeviceSynchronize();

    // Copy to host
    float* h_distances = (float*)malloc((numSteps - 1) * sizeof(float));
    cudaMemcpy(h_distances, d_distances, (numSteps - 1) * sizeof(float), cudaMemcpyDeviceToHost);

    // Compute mean and max (filter NaN/inf)
    float sum = 0.0f;
    float maxDist = 0.0f;
    int validCount = 0;
    for (int i = 0; i < numSteps - 1; i++) {
        float d = h_distances[i];
        if (!isfinite(d)) continue;
        sum += d;
        if (d > maxDist) maxDist = d;
        validCount++;
    }
    float meanDist = (validCount > 0) ? sum / validCount : 0.0f;

    outMaxCliff = maxDist;
    // Normalize smoothness: higher = smoother. Cap inverse at reasonable value.
    float smoothness = 1.0f / (meanDist + 1e-3f);

    cudaFree(d_mels);
    cudaFree(d_distances);
    free(paramA);
    free(paramB);
    free(h_distances);

    return smoothness;
}

//=============================================================================
// Scoring: Per-axis variance
// Sweep along one axis (hold other at midpoint), measure pairwise mel distance
//=============================================================================

static float compute_axis_variance(
    SweepBuffers* sweep,
    const ParamConfig& cfg,
    int axisIdx,
    int numSteps,
    int samplesPerFormula
) {
    int rangeMin = cfg.slots[axisIdx].rangeMin;
    int rangeMax = cfg.slots[axisIdx].rangeMax;

    int otherValue = 0;
    if (cfg.numSlots == 2) {
        int otherIdx = 1 - axisIdx;
        otherValue = (cfg.slots[otherIdx].rangeMin + cfg.slots[otherIdx].rangeMax) / 2;
    }

    int rangeSize = rangeMax - rangeMin + 1;
    if (numSteps > rangeSize) numSteps = rangeSize;
    if (numSteps < 2) return 0.0f;

    // Generate 1D sweep
    int* paramA = (int*)malloc(numSteps * sizeof(int));
    int* paramB = (int*)malloc(numSteps * sizeof(int));
    bool sweepA = (axisIdx == 0);
    sweep_generate_1d(paramA, paramB, numSteps, rangeMin, rangeMax, otherValue, sweepA);

    sweep_run(sweep, cfg.formula, paramA, paramB, numSteps);
    cudaDeviceSynchronize();

    // Compute mel spectrograms
    params::mel_init(numSteps, samplesPerFormula);
    float* d_mels;
    cudaMalloc(&d_mels, (size_t)numSteps * params::MEL_FLOATS_PER_SAMPLE * sizeof(float));
    params::audio_to_mel(sweep->d_audio, d_mels, numSteps, samplesPerFormula);
    cudaDeviceSynchronize();

    // Sample pairwise distances across the sweep
    // Use spread-out pairs to capture full-range diversity (not just adjacent)
    int maxPairs = 500;
    int numPairs = 0;
    float totalDist = 0.0f;

    // Evenly spaced pairs spanning the full range
    for (int i = 0; i < numSteps && numPairs < maxPairs; i++) {
        // Compare against points at 1/4, 1/2, 3/4 of the way through
        int offsets[] = { numSteps / 4, numSteps / 2, numSteps * 3 / 4 };
        for (int k = 0; k < 3 && numPairs < maxPairs; k++) {
            int j = (i + offsets[k]) % numSteps;
            if (j == i) continue;

            const float* melA_ptr = d_mels + (size_t)i * params::MEL_FLOATS_PER_SAMPLE;
            const float* melB_ptr = d_mels + (size_t)j * params::MEL_FLOATS_PER_SAMPLE;
            float dist = params::mel_l2_distance(melA_ptr, melB_ptr);
            if (isfinite(dist)) {
                totalDist += dist;
                numPairs++;
            }
        }
    }

    float meanDist = (numPairs > 0) ? totalDist / numPairs : 0.0f;

    cudaFree(d_mels);
    free(paramA);
    free(paramB);

    return meanDist;
}

//=============================================================================
// Scoring: Neural quality over grid
//=============================================================================

static void compute_neural_grid(
    SweepBuffers* sweep,
    const ParamConfig& cfg,
    int gridSize,
    int samplesPerFormula,
    float neuralThreshold,
    params::NeuralScorer* scorer,
    float& outMinNeural,
    float& outMeanNeural,
    float& outPassFraction,
    float* outQualityGrid,  // [gridA * gridB] or NULL
    int& outGridA,
    int& outGridB
) {
    outMinNeural = 0.0f;
    outMeanNeural = 0.0f;
    outPassFraction = 0.0f;
    outGridA = gridSize;
    outGridB = (cfg.numSlots == 2) ? gridSize : 1;
    int numPoints = outGridA * outGridB;

    if (!scorer || !scorer->isReady()) {
        // No neural — fill with defaults
        outMinNeural = 0.5f;
        outMeanNeural = 0.5f;
        outPassFraction = 1.0f;
        if (outQualityGrid) {
            for (int i = 0; i < numPoints; i++) outQualityGrid[i] = 0.5f;
        }
        return;
    }

    int rangeA_min = cfg.slots[0].rangeMin;
    int rangeA_max = cfg.slots[0].rangeMax;
    int rangeB_min = (cfg.numSlots == 2) ? cfg.slots[1].rangeMin : 0;
    int rangeB_max = (cfg.numSlots == 2) ? cfg.slots[1].rangeMax : 0;

    int* paramA = (int*)malloc(numPoints * sizeof(int));
    int* paramB = (int*)malloc(numPoints * sizeof(int));
    sweep_generate_grid(paramA, paramB, outGridA, outGridB, rangeA_min, rangeA_max, rangeB_min, rangeB_max);

    sweep_run(sweep, cfg.formula, paramA, paramB, numPoints);
    cudaDeviceSynchronize();

    // Mel spectrograms
    params::mel_init(numPoints, samplesPerFormula);
    float* d_mels;
    cudaMalloc(&d_mels, (size_t)numPoints * params::MEL_FLOATS_PER_SAMPLE * sizeof(float));
    params::audio_to_mel(sweep->d_audio, d_mels, numPoints, samplesPerFormula);
    cudaDeviceSynchronize();

    // Neural scoring
    float* d_scores;
    cudaMalloc(&d_scores, numPoints * sizeof(float));
    scorer->score(d_mels, numPoints, d_scores);
    cudaDeviceSynchronize();

    // Copy scores to host
    float* h_scores = (float*)malloc(numPoints * sizeof(float));
    cudaMemcpy(h_scores, d_scores, numPoints * sizeof(float), cudaMemcpyDeviceToHost);

    float minS = 1.0f, sumS = 0.0f;
    int passing = 0;
    for (int i = 0; i < numPoints; i++) {
        if (h_scores[i] < minS) minS = h_scores[i];
        sumS += h_scores[i];
        if (h_scores[i] >= neuralThreshold) passing++;
    }

    outMinNeural = minS;
    outMeanNeural = sumS / numPoints;
    outPassFraction = (float)passing / numPoints;

    if (outQualityGrid) {
        memcpy(outQualityGrid, h_scores, numPoints * sizeof(float));
    }

    cudaFree(d_mels);
    cudaFree(d_scores);
    free(paramA);
    free(paramB);
    free(h_scores);
}

//=============================================================================
// Full Search Pipeline
//=============================================================================

std::vector<ParamResult> search_parameterizations(
    const Formula& f,
    const ParamSearchConfig& config
) {
    auto candidates = find_candidate_positions(f, config.includeT);

    printf("Found %d candidate positions for parameterization\n", (int)candidates.size());
    for (int i = 0; i < (int)candidates.size(); i++) {
        int idx = candidates[i];
        int data = GET_TOKEN_DATA(f.tokens[idx]);
        int value = resolve_constant_host(data);
        int rmin, rmax;
        auto_detect_range(f, idx, rmin, rmax);
        printf("  [%d] token %d: value=%d  range=[%d, %d]\n", i, idx, value, rmin, rmax);
    }

    auto configs = enumerate_parameterizations(f, candidates, config.maxParams);
    printf("Enumerated %d parameterizations\n", (int)configs.size());

    if (configs.empty()) return {};

    // Initialize sweep buffers (enough for largest grid we'll use)
    int maxGridSize = config.gridSize;
    int maxGridPoints = maxGridSize * maxGridSize;
    // Also need enough for 1D smoothness sweeps (up to 256 steps)
    int smoothnessSteps = 64;  // Number of steps for smoothness measurement
    if (smoothnessSteps > maxGridPoints) maxGridPoints = smoothnessSteps;

    SweepBuffers sweep;
    sweep_init(&sweep, maxGridPoints, config.samplesPerFormula);

    // Try loading neural scorer
    params::NeuralScorer* scorer = nullptr;
#ifdef ENABLE_NEURAL
    scorer = new params::NeuralScorer();
    if (!scorer->load("models/tensorrt/student_fitness.plan")) {
        printf("Warning: neural scorer not available, using default scores\n");
        delete scorer;
        scorer = nullptr;
    }
#endif

    // Score each parameterization
    std::vector<ParamResult> results;
    int numConfigs = (int)configs.size();

    for (int c = 0; c < numConfigs; c++) {
        ParamConfig& cfg = configs[c];

        char buf[256];
        formula_to_string(&cfg.formula, buf, sizeof(buf));
        printf("\n  Scoring [%d/%d]: %s\n", c + 1, numConfigs, buf);

        // Write progress to dashboard
        char origBuf[256];
        formula_to_string(&f, origBuf, sizeof(origBuf));
        params::dashboard_write_progress(origBuf, c + 1, numConfigs, buf);

        ParamScores scores;
        memset(&scores, 0, sizeof(scores));

        // Smoothness along A
        scores.smoothnessA = compute_axis_smoothness(
            &sweep, cfg, 0, smoothnessSteps, config.samplesPerFormula, scores.maxCliff);
        printf("    smoothnessA=%.2f", scores.smoothnessA);

        // Smoothness along B (if 2 params)
        if (cfg.numSlots == 2) {
            float cliffB;
            scores.smoothnessB = compute_axis_smoothness(
                &sweep, cfg, 1, smoothnessSteps, config.samplesPerFormula, cliffB);
            if (cliffB > scores.maxCliff) scores.maxCliff = cliffB;
            printf("  smoothnessB=%.2f", scores.smoothnessB);

            scores.smoothness = sqrtf(scores.smoothnessA * scores.smoothnessB);
        } else {
            scores.smoothnessB = 0.0f;
            scores.smoothness = scores.smoothnessA;
        }

        // Per-axis variance
        int varianceSteps = (config.gridSize > 32) ? 32 : config.gridSize;
        scores.varianceA = compute_axis_variance(&sweep, cfg, 0, varianceSteps, config.samplesPerFormula);
        printf("  varA=%.2f", scores.varianceA);

        if (cfg.numSlots == 2) {
            scores.varianceB = compute_axis_variance(&sweep, cfg, 1, varianceSteps, config.samplesPerFormula);
            printf("  varB=%.2f", scores.varianceB);
            scores.variance = sqrtf(scores.varianceA * scores.varianceB);
        } else {
            scores.varianceB = 0.0f;
            scores.variance = scores.varianceA;
        }
        printf("  var=%.2f", scores.variance);

        // Neural quality grid
        int neuralGrid = config.gridSize;
        float* qualityGrid = (float*)malloc(neuralGrid * neuralGrid * sizeof(float));
        int gridA, gridB;
        compute_neural_grid(&sweep, cfg, neuralGrid, config.samplesPerFormula,
                           config.neuralThreshold, scorer,
                           scores.minNeural, scores.meanNeural, scores.passFraction,
                           qualityGrid, gridA, gridB);
        printf("  neural=%.2f (pass=%.0f%%)", scores.meanNeural, scores.passFraction * 100);

        // Combined score — per-axis quality ensures both axes contribute
        float neuralFactor = (scores.minNeural >= config.neuralThreshold) ? 1.0f :
                             (scores.minNeural / config.neuralThreshold);
        if (neuralFactor < 0.0f) neuralFactor = 0.0f;
        if (neuralFactor > 1.0f) neuralFactor = 1.0f;

        // Per-axis quality: variance with a smoothness bonus (not multiplied raw)
        // Smoothness is capped so a flat axis can't inflate the score
        // qualityAxis = variance * min(smoothness, smoothnessCap) / smoothnessCap
        // This rewards smooth+varied axes and penalises flat or chaotic ones
        float smoothCap = 10.0f;  // Smoothness above this doesn't help further
        float qualA = scores.varianceA * fminf(scores.smoothnessA, smoothCap) / smoothCap;
        float qualB = scores.varianceB * fminf(scores.smoothnessB, smoothCap) / smoothCap;

        float axisQuality;
        if (cfg.numSlots == 2) {
            // Min-axis scoring: only as good as the weakest axis
            // If one axis has no variation, score → 0 regardless of the other
            axisQuality = fminf(qualA, qualB);
            printf("  qualA=%.2f qualB=%.2f min=%.2f", qualA, qualB, axisQuality);
        } else {
            axisQuality = qualA;
        }

        scores.combined = axisQuality * neuralFactor;
        if (!isfinite(scores.combined)) scores.combined = 0.0f;
        printf("  combined=%.4f\n", scores.combined);

        ParamResult r;
        r.config = cfg;
        r.scores = scores;
        r.rank = 0;
        r.qualityGrid = qualityGrid;
        r.gridSizeA = gridA;
        r.gridSizeB = gridB;
        results.push_back(r);
    }

    // Sort by combined score descending
    std::sort(results.begin(), results.end(), [](const ParamResult& a, const ParamResult& b) {
        return a.scores.combined > b.scores.combined;
    });

    // Assign ranks and trim to topN
    for (int i = 0; i < (int)results.size(); i++) {
        results[i].rank = i + 1;
    }
    if ((int)results.size() > config.topN) {
        // Free quality grids of trimmed results
        for (int i = config.topN; i < (int)results.size(); i++) {
            if (results[i].qualityGrid) free(results[i].qualityGrid);
        }
        results.resize(config.topN);
    }

    // Cleanup
    sweep_free(&sweep);
    if (scorer) delete scorer;

    return results;
}
