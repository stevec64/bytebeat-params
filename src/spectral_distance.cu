#include "spectral_distance.h"
#include <cstdio>
#include <cstring>
#include <cmath>
#include <cstdlib>

namespace params {

//=============================================================================
// Mel Scale Conversion
//=============================================================================

__host__ __device__ float hzToMel(float hz) {
    return 2595.0f * log10f(1.0f + hz / 700.0f);
}

__host__ __device__ float melToHz(float mel) {
    return 700.0f * (powf(10.0f, mel / 2595.0f) - 1.0f);
}

//=============================================================================
// Mel Filterbank
//=============================================================================

struct MelFilterbank {
    float* d_filterbank;    // [MEL_BINS, FFT_SIZE/2+1]
    int numMelBins;
    int numFftBins;
    bool initialized;
};

static void createMelFilterbank(MelFilterbank* fb, int sampleRate, int fftSize,
                                 int numMelBins, float fMin, float fMax) {
    fb->numMelBins = numMelBins;
    fb->numFftBins = fftSize / 2 + 1;
    fb->initialized = false;

    int filterSize = numMelBins * fb->numFftBins;
    float* h_filterbank = (float*)calloc(filterSize, sizeof(float));

    float melMin = hzToMel(fMin);
    float melMax = hzToMel(fMax);

    int numPoints = numMelBins + 2;
    float* melPoints = (float*)malloc(numPoints * sizeof(float));
    float* hzPoints = (float*)malloc(numPoints * sizeof(float));
    int* binPoints = (int*)malloc(numPoints * sizeof(int));

    for (int i = 0; i < numPoints; i++) {
        melPoints[i] = melMin + (melMax - melMin) * i / (numPoints - 1);
        hzPoints[i] = melToHz(melPoints[i]);
        binPoints[i] = (int)floorf((fftSize + 1) * hzPoints[i] / sampleRate);
        if (binPoints[i] >= fb->numFftBins) binPoints[i] = fb->numFftBins - 1;
        if (binPoints[i] < 0) binPoints[i] = 0;
    }

    for (int m = 0; m < numMelBins; m++) {
        int startBin = binPoints[m];
        int peakBin = binPoints[m + 1];
        int endBin = binPoints[m + 2];

        for (int k = startBin; k < peakBin; k++) {
            if (peakBin != startBin)
                h_filterbank[m * fb->numFftBins + k] = (float)(k - startBin) / (peakBin - startBin);
        }
        for (int k = peakBin; k <= endBin; k++) {
            if (endBin != peakBin)
                h_filterbank[m * fb->numFftBins + k] = (float)(endBin - k) / (endBin - peakBin);
        }
    }

    cudaMalloc(&fb->d_filterbank, filterSize * sizeof(float));
    cudaMemcpy(fb->d_filterbank, h_filterbank, filterSize * sizeof(float), cudaMemcpyHostToDevice);
    fb->initialized = true;

    free(h_filterbank);
    free(melPoints);
    free(hzPoints);
    free(binPoints);
}

static void freeMelFilterbank(MelFilterbank* fb) {
    if (fb->d_filterbank) {
        cudaFree(fb->d_filterbank);
        fb->d_filterbank = nullptr;
    }
    fb->initialized = false;
}

//=============================================================================
// CUDA Kernels
//=============================================================================

__global__ void extractFramesKernel(
    const uint8_t* audio,
    float* frames,
    int batchSize, int audioLength, int numFrames, int fftSize, int hopSize)
{
    int idx = blockIdx.x * blockDim.x + threadIdx.x;
    int totalElements = batchSize * numFrames * fftSize;
    if (idx >= totalElements) return;

    int batch = idx / (numFrames * fftSize);
    int frame = (idx % (numFrames * fftSize)) / fftSize;
    int sample = idx % fftSize;

    int audioPos = frame * hopSize + sample;
    float window = 0.5f * (1.0f - cosf(2.0f * 3.14159265f * sample / (fftSize - 1)));

    float value = 0.0f;
    if (audioPos < audioLength) {
        int audioIdx = batch * audioLength + audioPos;
        value = (float)audio[audioIdx] / 127.5f - 1.0f;
    }

    frames[idx] = value * window;
}

__global__ void powerSpectrumKernel(
    const cufftComplex* fftOutput, float* powerSpec,
    int totalFrames, int numFftBins)
{
    int idx = blockIdx.x * blockDim.x + threadIdx.x;
    if (idx >= totalFrames * numFftBins) return;

    float real = fftOutput[idx].x;
    float imag = fftOutput[idx].y;
    powerSpec[idx] = real * real + imag * imag;
}

__global__ void melFilterbankKernel(
    const float* powerSpec, const float* filterbank, float* melSpec,
    int batchSize, int numFrames, int numMelBins, int numFftBins)
{
    int idx = blockIdx.x * blockDim.x + threadIdx.x;
    if (idx >= batchSize * numFrames * numMelBins) return;

    int batch = idx / (numFrames * numMelBins);
    int frame = (idx % (numFrames * numMelBins)) / numMelBins;
    int mel = idx % numMelBins;

    float melValue = 0.0f;
    int powerIdx = (batch * numFrames + frame) * numFftBins;
    int filterIdx = mel * numFftBins;

    for (int k = 0; k < numFftBins; k++) {
        melValue += powerSpec[powerIdx + k] * filterbank[filterIdx + k];
    }

    const float LOG_OFFSET = 1e-6f;
    melSpec[idx] = logf(melValue + LOG_OFFSET);
}

__global__ void reshapeToCLAPKernel(
    const float* melSpec, float* clapInput,
    int batchSize, int numFrames, int numMelBins,
    int targetFrames, int targetBins)
{
    int idx = blockIdx.x * blockDim.x + threadIdx.x;
    if (idx >= batchSize * targetFrames * targetBins) return;

    int batch = idx / (targetFrames * targetBins);
    int frame = (idx % (targetFrames * targetBins)) / targetBins;
    int bin = idx % targetBins;

    float value = 0.0f;
    if (frame < numFrames && bin < numMelBins) {
        value = melSpec[batch * numFrames * numMelBins + frame * numMelBins + bin];
    }

    clapInput[idx] = value;
}

//=============================================================================
// L2 Distance Kernel
//=============================================================================

// Reduce L2 distance between two mel spectrograms
// Each block computes partial sum, then atomicAdd to output
__global__ void melL2DistanceKernel(
    const float* melsA,     // [MEL_TIME_FRAMES * MEL_BINS]
    const float* melsB,
    float* d_distance,      // Single float output
    int numElements)
{
    __shared__ float sharedSum[256];

    int idx = blockIdx.x * blockDim.x + threadIdx.x;
    float diff = 0.0f;
    if (idx < numElements) {
        diff = melsA[idx] - melsB[idx];
        diff = diff * diff;
    }

    sharedSum[threadIdx.x] = diff;
    __syncthreads();

    // Parallel reduction
    for (int stride = blockDim.x / 2; stride > 0; stride >>= 1) {
        if (threadIdx.x < stride) {
            sharedSum[threadIdx.x] += sharedSum[threadIdx.x + stride];
        }
        __syncthreads();
    }

    if (threadIdx.x == 0) {
        atomicAdd(d_distance, sharedSum[0]);
    }
}

// Batch adjacent distances: distance between consecutive mel specs
__global__ void adjacentDistancesKernel(
    const float* mels,      // [count, MEL_TIME_FRAMES * MEL_BINS]
    float* distances,       // [count-1]
    int count,
    int melSize)
{
    int pairIdx = blockIdx.y;  // Which pair (0 to count-2)
    int idx = blockIdx.x * blockDim.x + threadIdx.x;

    if (pairIdx >= count - 1 || idx >= melSize) return;

    __shared__ float sharedSum[256];

    const float* melA = mels + (size_t)pairIdx * melSize;
    const float* melB = mels + (size_t)(pairIdx + 1) * melSize;

    float diff = melA[idx] - melB[idx];
    sharedSum[threadIdx.x] = diff * diff;
    __syncthreads();

    for (int stride = blockDim.x / 2; stride > 0; stride >>= 1) {
        if (threadIdx.x < stride) {
            sharedSum[threadIdx.x] += sharedSum[threadIdx.x + stride];
        }
        __syncthreads();
    }

    if (threadIdx.x == 0) {
        atomicAdd(&distances[pairIdx], sharedSum[0]);
    }
}

//=============================================================================
// Mel Spectrogram Context
//=============================================================================

struct MelContext {
    MelFilterbank filterbank;
    float* d_frames;
    cufftComplex* d_fftOutput;
    float* d_powerSpec;
    float* d_melSpec;
    cufftHandle fftPlan;
    int batchSize;
    int audioLength;
    int numFrames;
    bool initialized;
};

static MelContext g_mel = {};

void mel_init(int maxBatchSize, int audioLength) {
    if (g_mel.initialized) {
        if (maxBatchSize <= g_mel.batchSize && audioLength == g_mel.audioLength) return;
        mel_free();
    }

    g_mel.batchSize = maxBatchSize;
    g_mel.audioLength = audioLength;
    g_mel.numFrames = (audioLength - FFT_SIZE) / HOP_SIZE + 1;

    int totalFrames = maxBatchSize * g_mel.numFrames;
    int numFftBins = FFT_SIZE / 2 + 1;

    createMelFilterbank(&g_mel.filterbank, 8000, FFT_SIZE, MEL_BINS, 0.0f, 4000.0f);

    cudaMalloc(&g_mel.d_frames, (size_t)totalFrames * FFT_SIZE * sizeof(float));
    cudaMalloc(&g_mel.d_fftOutput, (size_t)totalFrames * numFftBins * sizeof(cufftComplex));
    cudaMalloc(&g_mel.d_powerSpec, (size_t)totalFrames * numFftBins * sizeof(float));
    cudaMalloc(&g_mel.d_melSpec, (size_t)totalFrames * MEL_BINS * sizeof(float));

    int n[1] = {FFT_SIZE};
    cufftPlanMany(&g_mel.fftPlan, 1, n,
                  NULL, 1, FFT_SIZE,
                  NULL, 1, numFftBins,
                  CUFFT_R2C, totalFrames);

    g_mel.initialized = true;
    printf("Mel context initialized: %d frames/sample, batch=%d\n", g_mel.numFrames, maxBatchSize);
}

void mel_free() {
    if (!g_mel.initialized) return;

    freeMelFilterbank(&g_mel.filterbank);
    if (g_mel.d_frames) cudaFree(g_mel.d_frames);
    if (g_mel.d_fftOutput) cudaFree(g_mel.d_fftOutput);
    if (g_mel.d_powerSpec) cudaFree(g_mel.d_powerSpec);
    if (g_mel.d_melSpec) cudaFree(g_mel.d_melSpec);
    cufftDestroy(g_mel.fftPlan);

    memset(&g_mel, 0, sizeof(g_mel));
}

void audio_to_mel(const uint8_t* d_audio, float* d_melSpec,
                  int batchSize, int audioLength, cudaStream_t stream) {
    if (!g_mel.initialized || batchSize > g_mel.batchSize || audioLength != g_mel.audioLength) {
        mel_init(batchSize, audioLength);
    }

    int numFrames = g_mel.numFrames;
    int numFftBins = FFT_SIZE / 2 + 1;
    int totalFrames = batchSize * numFrames;
    int blockSize = 256;

    // Step 1: Extract windowed frames
    int n1 = batchSize * numFrames * FFT_SIZE;
    extractFramesKernel<<<(n1 + blockSize - 1) / blockSize, blockSize, 0, stream>>>(
        d_audio, g_mel.d_frames, batchSize, audioLength, numFrames, FFT_SIZE, HOP_SIZE);

    // Step 2: Batched FFT
    cufftSetStream(g_mel.fftPlan, stream);
    cufftExecR2C(g_mel.fftPlan, g_mel.d_frames, g_mel.d_fftOutput);

    // Step 3: Power spectrum
    int n3 = totalFrames * numFftBins;
    powerSpectrumKernel<<<(n3 + blockSize - 1) / blockSize, blockSize, 0, stream>>>(
        g_mel.d_fftOutput, g_mel.d_powerSpec, totalFrames, numFftBins);

    // Step 4: Mel filterbank
    int n4 = totalFrames * MEL_BINS;
    melFilterbankKernel<<<(n4 + blockSize - 1) / blockSize, blockSize, 0, stream>>>(
        g_mel.d_powerSpec, g_mel.filterbank.d_filterbank, g_mel.d_melSpec,
        batchSize, numFrames, MEL_BINS, numFftBins);

    // Step 5: Reshape to [batch, 1, 1001, 64]
    int n5 = batchSize * MEL_TIME_FRAMES * MEL_BINS;
    reshapeToCLAPKernel<<<(n5 + blockSize - 1) / blockSize, blockSize, 0, stream>>>(
        g_mel.d_melSpec, d_melSpec, batchSize, numFrames, MEL_BINS, MEL_TIME_FRAMES, MEL_BINS);
}

float mel_l2_distance(const float* d_melA, const float* d_melB, cudaStream_t stream) {
    int numElements = MEL_TIME_FRAMES * MEL_BINS;
    int blockSize = 256;
    int numBlocks = (numElements + blockSize - 1) / blockSize;

    float* d_dist;
    cudaMalloc(&d_dist, sizeof(float));
    cudaMemsetAsync(d_dist, 0, sizeof(float), stream);

    melL2DistanceKernel<<<numBlocks, blockSize, 0, stream>>>(
        d_melA, d_melB, d_dist, numElements);

    float dist;
    cudaMemcpy(&dist, d_dist, sizeof(float), cudaMemcpyDeviceToHost);
    cudaFree(d_dist);

    return sqrtf(dist);
}

void mel_adjacent_distances(const float* d_mels, float* d_distances,
                            int count, cudaStream_t stream) {
    if (count < 2) return;

    int melSize = MEL_TIME_FRAMES * MEL_BINS;
    int blockSize = 256;
    int numBlocksX = (melSize + blockSize - 1) / blockSize;

    // Zero output
    cudaMemsetAsync(d_distances, 0, (count - 1) * sizeof(float), stream);

    // 2D grid: X = element blocks, Y = pairs
    dim3 grid(numBlocksX, count - 1);
    dim3 block(blockSize);

    adjacentDistancesKernel<<<grid, block, 0, stream>>>(
        d_mels, d_distances, count, melSize);

    // Take sqrt on host (small array)
    float* h_dist = (float*)malloc((count - 1) * sizeof(float));
    cudaMemcpy(h_dist, d_distances, (count - 1) * sizeof(float), cudaMemcpyDeviceToHost);
    for (int i = 0; i < count - 1; i++) {
        h_dist[i] = sqrtf(h_dist[i]);
    }
    cudaMemcpy(d_distances, h_dist, (count - 1) * sizeof(float), cudaMemcpyHostToDevice);
    free(h_dist);
}

} // namespace params
