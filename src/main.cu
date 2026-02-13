#include "bytebeat_types.h"
#include "formula_eval.h"
#include "formula_utils.h"
#include "formula_parser.h"
#include "param_types.h"
#include "param_search.h"
#include "spectral_distance.h"
#include "live_dashboard.h"
#include <cuda_runtime.h>
#include <cstdio>
#include <cstring>
#include <cstdlib>
#include <vector>
#include <string>
#include <algorithm>
#ifdef _WIN32
#include <windows.h>
#else
#include <unistd.h>
#endif

//=============================================================================
// CLI Argument Parsing
//=============================================================================

struct CliArgs {
    const char* formula;
    const char* file;
    int topN;
    int maxParams;
    int gridSize;
    bool dashboard;
    bool batch;
    bool help;
};

static CliArgs parse_args(int argc, char** argv) {
    CliArgs args;
    args.formula = nullptr;
    args.file = nullptr;
    args.topN = 10;
    args.maxParams = 2;
    args.gridSize = 64;
    args.dashboard = false;
    args.batch = false;
    args.help = false;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--formula") == 0 && i + 1 < argc) {
            args.formula = argv[++i];
        } else if (strcmp(argv[i], "--file") == 0 && i + 1 < argc) {
            args.file = argv[++i];
        } else if (strcmp(argv[i], "--top") == 0 && i + 1 < argc) {
            args.topN = atoi(argv[++i]);
        } else if (strcmp(argv[i], "--max-params") == 0 && i + 1 < argc) {
            args.maxParams = atoi(argv[++i]);
        } else if (strcmp(argv[i], "--grid-size") == 0 && i + 1 < argc) {
            args.gridSize = atoi(argv[++i]);
        } else if (strcmp(argv[i], "--dashboard") == 0) {
            args.dashboard = true;
        } else if (strcmp(argv[i], "--batch") == 0) {
            args.batch = true;
        } else if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) {
            args.help = true;
        }
    }
    return args;
}

static void print_usage() {
    printf("ByteBeat Parameter Search\n");
    printf("Usage:\n");
    printf("  bytebeat_params --formula \"t*(t>>8&t>>13)\"\n");
    printf("  bytebeat_params --file data/formulas.json --top 10\n");
    printf("  bytebeat_params --formula \"t*(t>>8)\" --max-params 2 --grid-size 64\n");
    printf("  bytebeat_params --formula \"t*(t>>8)\" --dashboard\n");
    printf("\nOptions:\n");
    printf("  --formula <expr>    Formula expression to parameterize\n");
    printf("  --file <path>       JSON file with formula corpus\n");
    printf("  --top <n>           Number of top results (default: 10)\n");
    printf("  --max-params <n>    Max parameters 1 or 2 (default: 2)\n");
    printf("  --grid-size <n>     Grid resolution per axis (default: 64)\n");
    printf("  --dashboard         Enable live web dashboard\n");
    printf("  --help              Show this message\n");
}

//=============================================================================
// Simple JSON Helpers (no external deps)
//=============================================================================

// Escape a string for JSON output
static std::string json_escape(const char* s) {
    std::string out;
    while (*s) {
        if (*s == '"') out += "\\\"";
        else if (*s == '\\') out += "\\\\";
        else if (*s == '\n') out += "\\n";
        else out += *s;
        s++;
    }
    return out;
}

// Write results as JSON to file
static void write_results_json(
    const char* path,
    const char* formulaStr,
    const std::vector<ParamResult>& results
) {
    FILE* f = fopen(path, "w");
    if (!f) {
        fprintf(stderr, "Error: could not open %s for writing\n", path);
        return;
    }

    fprintf(f, "{\n");
    fprintf(f, "  \"formula\": \"%s\",\n", json_escape(formulaStr).c_str());
    fprintf(f, "  \"parameterizations\": [\n");

    for (int i = 0; i < (int)results.size(); i++) {
        const ParamResult& r = results[i];
        const ParamConfig& cfg = r.config;

        char exprBuf[512];
        formula_to_string(&cfg.formula, exprBuf, sizeof(exprBuf));

        fprintf(f, "    {\n");
        fprintf(f, "      \"rank\": %d,\n", r.rank);
        fprintf(f, "      \"expression\": \"%s\",\n", json_escape(exprBuf).c_str());

        // Params
        fprintf(f, "      \"params\": {\n");
        for (int s = 0; s < cfg.numSlots; s++) {
            const ParamSlot& slot = cfg.slots[s];
            fprintf(f, "        \"%c\": {\"position\": %d, \"original\": %d, \"min\": %d, \"max\": %d}%s\n",
                    slot.name, slot.tokenIndex, slot.originalValue, slot.rangeMin, slot.rangeMax,
                    (s < cfg.numSlots - 1) ? "," : "");
        }
        fprintf(f, "      },\n");

        // Scores
        fprintf(f, "      \"scores\": {\n");
        fprintf(f, "        \"smoothnessA\": %.4f, \"smoothnessB\": %.4f,\n",
                r.scores.smoothnessA, r.scores.smoothnessB);
        fprintf(f, "        \"smoothness\": %.4f, \"maxCliff\": %.4f,\n",
                r.scores.smoothness, r.scores.maxCliff);
        fprintf(f, "        \"varianceA\": %.4f, \"varianceB\": %.4f,\n",
                r.scores.varianceA, r.scores.varianceB);
        fprintf(f, "        \"variance\": %.4f,\n", r.scores.variance);
        fprintf(f, "        \"minNeural\": %.4f, \"meanNeural\": %.4f, \"passFraction\": %.4f,\n",
                r.scores.minNeural, r.scores.meanNeural, r.scores.passFraction);
        fprintf(f, "        \"combined\": %.6f\n", r.scores.combined);
        fprintf(f, "      }");

        // Quality grid
        if (r.qualityGrid && r.gridSizeA > 0 && r.gridSizeB > 0) {
            fprintf(f, ",\n      \"qualityGrid\": {\n");
            fprintf(f, "        \"gridSizeA\": %d, \"gridSizeB\": %d,\n", r.gridSizeA, r.gridSizeB);
            fprintf(f, "        \"rangeA\": [%d, %d], \"rangeB\": [%d, %d],\n",
                    cfg.slots[0].rangeMin, cfg.slots[0].rangeMax,
                    (cfg.numSlots == 2) ? cfg.slots[1].rangeMin : 0,
                    (cfg.numSlots == 2) ? cfg.slots[1].rangeMax : 0);
            fprintf(f, "        \"heights\": [\n");
            for (int a = 0; a < r.gridSizeA; a++) {
                fprintf(f, "          [");
                for (int b = 0; b < r.gridSizeB; b++) {
                    fprintf(f, "%.4f%s", r.qualityGrid[a * r.gridSizeB + b],
                            (b < r.gridSizeB - 1) ? ", " : "");
                }
                fprintf(f, "]%s\n", (a < r.gridSizeA - 1) ? "," : "");
            }
            fprintf(f, "        ]\n");
            fprintf(f, "      }\n");
        } else {
            fprintf(f, "\n");
        }

        fprintf(f, "    }%s\n", (i < (int)results.size() - 1) ? "," : "");
    }

    fprintf(f, "  ],\n");

    // Formula-level parameterizability score
    // Computed across all parameterizations, taking the best
    float bestParamScore = 0.0f;
    float bestPassFrac = 0.0f;
    float bestMeanNeural = 0.0f;
    float bestVariance = 0.0f;
    for (int i = 0; i < (int)results.size(); i++) {
        const ParamScores& s = results[i].scores;
        float varFactor = fminf(1.0f, s.variance / 100.0f);
        float score = s.passFraction * s.meanNeural * varFactor;
        if (score > bestParamScore) {
            bestParamScore = score;
            bestPassFrac = s.passFraction;
            bestMeanNeural = s.meanNeural;
            bestVariance = s.variance;
        }
    }
    const char* tier = "poor";
    if (bestParamScore > 0.5f) tier = "excellent";
    else if (bestParamScore > 0.2f) tier = "good";
    else if (bestParamScore > 0.05f) tier = "fair";

    fprintf(f, "  \"parameterizability\": {\n");
    fprintf(f, "    \"score\": %.4f,\n", bestParamScore);
    fprintf(f, "    \"tier\": \"%s\",\n", tier);
    fprintf(f, "    \"bestPassFraction\": %.4f,\n", bestPassFrac);
    fprintf(f, "    \"bestMeanNeural\": %.4f,\n", bestMeanNeural);
    fprintf(f, "    \"bestVariance\": %.4f\n", bestVariance);
    fprintf(f, "  }\n");
    fprintf(f, "}\n");
    fclose(f);

    printf("\nResults written to %s\n", path);
}

//=============================================================================
// Batch Result Entry
//=============================================================================

struct BatchEntry {
    std::string formula;
    std::string bestExpression;
    float paramScore;
    const char* tier;
    float bestPassFrac;
    float bestMeanNeural;
    float bestVariance;
    float bestCombined;
};

static BatchEntry compute_batch_entry(const char* formulaStr, const std::vector<ParamResult>& results) {
    BatchEntry entry;
    entry.formula = formulaStr;
    entry.paramScore = 0.0f;
    entry.bestPassFrac = 0.0f;
    entry.bestMeanNeural = 0.0f;
    entry.bestVariance = 0.0f;
    entry.bestCombined = 0.0f;
    entry.bestExpression = formulaStr;

    for (int i = 0; i < (int)results.size(); i++) {
        const ParamScores& s = results[i].scores;
        float varFactor = fminf(1.0f, s.variance / 100.0f);
        float score = s.passFraction * s.meanNeural * varFactor;
        if (score > entry.paramScore) {
            entry.paramScore = score;
            entry.bestPassFrac = s.passFraction;
            entry.bestMeanNeural = s.meanNeural;
            entry.bestVariance = s.variance;
            entry.bestCombined = s.combined;
            char buf[512];
            formula_to_string(&results[i].config.formula, buf, sizeof(buf));
            entry.bestExpression = buf;
        }
    }

    if (entry.paramScore > 0.5f) entry.tier = "excellent";
    else if (entry.paramScore > 0.2f) entry.tier = "good";
    else if (entry.paramScore > 0.05f) entry.tier = "fair";
    else entry.tier = "poor";

    return entry;
}

static void write_batch_results_json(
    const char* path,
    std::vector<BatchEntry>& entries
) {
    // Sort by parameterizability score descending
    std::sort(entries.begin(), entries.end(),
        [](const BatchEntry& a, const BatchEntry& b) { return a.paramScore > b.paramScore; });

    FILE* f = fopen(path, "w");
    if (!f) {
        fprintf(stderr, "Error: could not open %s for writing\n", path);
        return;
    }

    fprintf(f, "{\n  \"type\": \"batch\",\n  \"count\": %d,\n  \"formulas\": [\n", (int)entries.size());

    for (int i = 0; i < (int)entries.size(); i++) {
        const BatchEntry& e = entries[i];
        fprintf(f, "    {\n");
        fprintf(f, "      \"rank\": %d,\n", i + 1);
        fprintf(f, "      \"formula\": \"%s\",\n", json_escape(e.formula.c_str()).c_str());
        fprintf(f, "      \"bestExpression\": \"%s\",\n", json_escape(e.bestExpression.c_str()).c_str());
        fprintf(f, "      \"paramScore\": %.4f,\n", e.paramScore);
        fprintf(f, "      \"tier\": \"%s\",\n", e.tier);
        fprintf(f, "      \"bestPassFraction\": %.4f,\n", e.bestPassFrac);
        fprintf(f, "      \"bestMeanNeural\": %.4f,\n", e.bestMeanNeural);
        fprintf(f, "      \"bestVariance\": %.4f,\n", e.bestVariance);
        fprintf(f, "      \"bestCombined\": %.6f\n", e.bestCombined);
        fprintf(f, "    }%s\n", (i < (int)entries.size() - 1) ? "," : "");
    }

    fprintf(f, "  ]\n}\n");
    fclose(f);
    printf("\nBatch results written to %s\n", path);
}

//=============================================================================
// Process formula for batch mode — returns results without writing per-formula JSON
//=============================================================================

static std::vector<ParamResult> process_formula_batch(
    const char* formulaStr,
    const ParamSearchConfig& config,
    int index,
    int total
) {
    printf("\n[%d/%d] ========================================\n", index + 1, total);
    printf("Formula: %s\n", formulaStr);
    printf("========================================\n");

    // Write batch progress
    params::dashboard_write_batch_progress(formulaStr, index + 1, total);

    ParseResult pr = parse_expression(formulaStr);
    if (!pr.success) {
        fprintf(stderr, "Parse error at position %d: %s\n", pr.errorPos, pr.error);
        return {};
    }

    char buf[512];
    formula_to_string(&pr.formula, buf, sizeof(buf));
    printf("Parsed:  %s\n", buf);

    auto results = search_parameterizations(pr.formula, config);

    if (results.empty()) {
        printf("No parameterizable candidates found.\n");
        return {};
    }

    printf("  Best combined: %.4f\n", results[0].scores.combined);

    // Free quality grids (not needed for batch ranking)
    for (auto& r : results) {
        if (r.qualityGrid) { free(r.qualityGrid); r.qualityGrid = nullptr; }
    }

    return results;
}

//=============================================================================
// Simple JSON Formula Extraction
// Extracts "formula" values from a JSON array
//=============================================================================

static std::vector<std::string> load_formulas_from_json(const char* path) {
    std::vector<std::string> formulas;

    FILE* f = fopen(path, "r");
    if (!f) {
        fprintf(stderr, "Error: could not open %s\n", path);
        return formulas;
    }

    // Read entire file
    fseek(f, 0, SEEK_END);
    long size = ftell(f);
    fseek(f, 0, SEEK_SET);

    char* buf = (char*)malloc(size + 1);
    fread(buf, 1, size, f);
    buf[size] = '\0';
    fclose(f);

    // Simple extraction: find "formula": "..." patterns
    const char* p = buf;
    while ((p = strstr(p, "\"formula\"")) != nullptr) {
        p += 9;  // skip "formula"
        // Skip whitespace and colon
        while (*p == ' ' || *p == ':' || *p == '\t') p++;
        if (*p == '"') {
            p++;
            const char* start = p;
            while (*p && *p != '"') {
                if (*p == '\\') p++;  // skip escaped chars
                p++;
            }
            std::string formula(start, p - start);
            formulas.push_back(formula);
            if (*p == '"') p++;
        }
    }

    free(buf);
    return formulas;
}

//=============================================================================
// Hardcoded Formula Test (Phase 1 verification)
//=============================================================================

static void test_hardcoded_formula() {
    printf("=== Phase 1 Verification: Hardcoded Formula ===\n\n");

    // Build t*(t>>8) in RPN: [t, t, 8, >>, *]
    Formula f;
    f.length = 5;
    f.tokens[0] = MAKE_T_TOKEN();
    f.tokens[1] = MAKE_T_TOKEN();
    f.tokens[2] = MAKE_VALUE_TOKEN(8);
    f.tokens[3] = MAKE_OP_TOKEN(OP_SHR);
    f.tokens[4] = MAKE_OP_TOKEN(OP_MUL);

    char buf[256];
    formula_to_string(&f, buf, sizeof(buf));
    printf("Formula: %s\n", buf);
    printf("Valid: %s\n", formula_is_valid(&f) ? "yes" : "no");
    formula_print_tokens(&f);

    // GPU evaluation test
    Formula* d_formula;
    uint8_t* d_audio;
    int* d_paramA;
    int* d_paramB;

    int samplesPerFormula = 20;
    cudaMalloc(&d_formula, sizeof(Formula));
    cudaMalloc(&d_audio, samplesPerFormula);
    cudaMalloc(&d_paramA, sizeof(int));
    cudaMalloc(&d_paramB, sizeof(int));

    cudaMemcpy(d_formula, &f, sizeof(Formula), cudaMemcpyHostToDevice);
    int zero = 0;
    cudaMemcpy(d_paramA, &zero, sizeof(int), cudaMemcpyHostToDevice);
    cudaMemcpy(d_paramB, &zero, sizeof(int), cudaMemcpyHostToDevice);

    dim3 grid(1, 1);
    dim3 block(256);
    paramSweepEvalKernel<<<grid, block>>>(d_formula, d_audio, d_paramA, d_paramB, 1, samplesPerFormula, 0);
    cudaDeviceSynchronize();

    uint8_t samples[20];
    cudaMemcpy(samples, d_audio, 20, cudaMemcpyDeviceToHost);

    printf("\nFirst 20 samples of t*(t>>8):\n");
    bool ok = true;
    for (int i = 0; i < 20; i++) {
        int expected = (i * (i >> 8)) & 0xFF;
        if (samples[i] != expected) ok = false;
        printf("  t=%2d: GPU=%3d  CPU=%3d  %s\n", i, samples[i], expected,
               (samples[i] == expected) ? "OK" : "MISMATCH");
    }
    printf("Result: %s\n", ok ? "PASSED" : "FAILED");

    cudaFree(d_formula);
    cudaFree(d_audio);
    cudaFree(d_paramA);
    cudaFree(d_paramB);
}

//=============================================================================
// Process a single formula
//=============================================================================

static void process_formula(const char* formulaStr, const ParamSearchConfig& config) {
    printf("\n========================================\n");
    printf("Formula: %s\n", formulaStr);
    printf("========================================\n");

    ParseResult pr = parse_expression(formulaStr);
    if (!pr.success) {
        fprintf(stderr, "Parse error at position %d: %s\n", pr.errorPos, pr.error);
        return;
    }

    char buf[512];
    formula_to_string(&pr.formula, buf, sizeof(buf));
    printf("Parsed:  %s\n", buf);
    formula_print_tokens(&pr.formula);

    auto results = search_parameterizations(pr.formula, config);

    if (results.empty()) {
        printf("No parameterizable candidates found.\n");
        return;
    }

    printf("\n--- Top %d Parameterizations ---\n", (int)results.size());
    for (int i = 0; i < (int)results.size(); i++) {
        auto& r = results[i];
        formula_to_string(&r.config.formula, buf, sizeof(buf));
        printf("  #%d: %s\n", r.rank, buf);
        printf("      smoothness=%.2f  variance=%.2f  neural=%.2f  combined=%.4f\n",
               r.scores.smoothness, r.scores.variance, r.scores.meanNeural, r.scores.combined);
    }

    // Write JSON
    write_results_json("output/results.json", formulaStr, results);

    // Cleanup quality grids
    for (auto& r : results) {
        if (r.qualityGrid) { free(r.qualityGrid); r.qualityGrid = nullptr; }
    }
}

//=============================================================================
// Dashboard Mode — poll for commands, run searches, write state
//=============================================================================

static void run_dashboard_mode(const char* initialFormula, const ParamSearchConfig& config) {
    printf("\n=== Dashboard Mode ===\n");
    printf("Waiting for commands from web dashboard (port 3002)\n");
    printf("Press Ctrl+C to exit\n\n");

    std::vector<ParamResult> currentResults;
    std::string currentFormula = initialFormula ? initialFormula : "";
    ParamSearchConfig cfg = config;

    // Run initial search if formula provided
    if (!currentFormula.empty()) {
        params::dashboard_write_state(currentFormula.c_str(), currentResults, -1, 0, 0, 0.0f, "searching");
        process_formula(currentFormula.c_str(), cfg);
        params::dashboard_write_state(currentFormula.c_str(), currentResults, 0, 0, 0, 0.0f, "idle");
    } else {
        params::dashboard_write_state("", currentResults, -1, 0, 0, 0.0f, "idle");
    }

    // Poll loop
    while (true) {
        auto ctrl = params::dashboard_read_control();

        if (ctrl.hasCommand) {
            if (ctrl.command == "search" && !ctrl.formula.empty()) {
                printf("Dashboard: search '%s'\n", ctrl.formula.c_str());
                currentFormula = ctrl.formula;
                params::dashboard_write_state(currentFormula.c_str(), currentResults, -1, 0, 0, 0.0f, "searching");
                process_formula(currentFormula.c_str(), cfg);
                params::dashboard_write_state(currentFormula.c_str(), currentResults, 0, 0, 0, 0.0f, "idle");
            } else if (ctrl.command == "set-params") {
                printf("Dashboard: set-params a=%d b=%d\n", ctrl.paramA, ctrl.paramB);
                params::dashboard_write_state(currentFormula.c_str(), currentResults,
                    ctrl.selectedIndex, ctrl.paramA, ctrl.paramB, 0.0f, "idle");
            }
        }

        // Sleep 100ms between polls
#ifdef _WIN32
        Sleep(100);
#else
        usleep(100000);
#endif
    }
}

//=============================================================================
// Main
//=============================================================================

int main(int argc, char** argv) {
    CliArgs args = parse_args(argc, argv);

    if (args.help) {
        print_usage();
        return 0;
    }

    // If no formula specified, run Phase 1 verification test
    if (!args.formula && !args.file) {
        test_hardcoded_formula();
        return 0;
    }

    ParamSearchConfig config = default_search_config();
    config.gridSize = args.gridSize;
    config.maxParams = args.maxParams;
    config.topN = args.topN;

    // Dashboard mode: run search then enter polling loop
    if (args.dashboard) {
        run_dashboard_mode(args.formula, config);
        params::mel_free();
        return 0;
    }

    if (args.formula) {
        process_formula(args.formula, config);
    }

    if (args.file) {
        auto formulas = load_formulas_from_json(args.file);
        printf("Loaded %d formulas from %s\n", (int)formulas.size(), args.file);

        if (args.batch) {
            // Batch mode: collect parameterizability scores and rank
            std::vector<BatchEntry> batchEntries;
            for (int i = 0; i < (int)formulas.size(); i++) {
                auto results = process_formula_batch(formulas[i].c_str(), config, i, (int)formulas.size());
                BatchEntry entry = compute_batch_entry(formulas[i].c_str(), results);
                batchEntries.push_back(entry);
            }

            // Print ranked summary
            std::sort(batchEntries.begin(), batchEntries.end(),
                [](const BatchEntry& a, const BatchEntry& b) { return a.paramScore > b.paramScore; });

            printf("\n\n=======================================\n");
            printf("  BATCH RESULTS — %d formulas ranked\n", (int)batchEntries.size());
            printf("=======================================\n\n");
            for (int i = 0; i < (int)batchEntries.size(); i++) {
                const BatchEntry& e = batchEntries[i];
                printf("  #%-3d [%-9s] %.4f  %s\n", i + 1, e.tier, e.paramScore, e.formula.c_str());
                printf("       best: %s\n", e.bestExpression.c_str());
            }

            write_batch_results_json("output/batch_results.json", batchEntries);
        } else {
            for (int i = 0; i < (int)formulas.size(); i++) {
                process_formula(formulas[i].c_str(), config);
            }
        }
    }

    // Cleanup mel context
    params::mel_free();

    return 0;
}
