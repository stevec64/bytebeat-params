#include "param_sweep.h"
#include "formula_eval.h"
#include <cuda_runtime.h>
#include <cstdio>
#include <cstdlib>
#include <cstring>

//=============================================================================
// Sweep Buffer Management
//=============================================================================

void sweep_init(SweepBuffers* buf, int maxGridPoints, int samplesPerFormula) {
    buf->maxGridPoints = maxGridPoints;
    buf->samplesPerFormula = samplesPerFormula;
    buf->initialized = false;

    cudaError_t err;

    err = cudaMalloc(&buf->d_formula, sizeof(Formula));
    if (err != cudaSuccess) {
        fprintf(stderr, "sweep_init: cudaMalloc formula failed: %s\n", cudaGetErrorString(err));
        return;
    }

    size_t audioBytes = (size_t)maxGridPoints * samplesPerFormula;
    err = cudaMalloc(&buf->d_audio, audioBytes);
    if (err != cudaSuccess) {
        fprintf(stderr, "sweep_init: cudaMalloc audio failed (%zu bytes): %s\n",
                audioBytes, cudaGetErrorString(err));
        return;
    }

    err = cudaMalloc(&buf->d_paramA, maxGridPoints * sizeof(int));
    if (err != cudaSuccess) {
        fprintf(stderr, "sweep_init: cudaMalloc paramA failed: %s\n", cudaGetErrorString(err));
        return;
    }

    err = cudaMalloc(&buf->d_paramB, maxGridPoints * sizeof(int));
    if (err != cudaSuccess) {
        fprintf(stderr, "sweep_init: cudaMalloc paramB failed: %s\n", cudaGetErrorString(err));
        return;
    }

    buf->initialized = true;
}

void sweep_free(SweepBuffers* buf) {
    if (buf->d_formula) { cudaFree(buf->d_formula); buf->d_formula = nullptr; }
    if (buf->d_audio)   { cudaFree(buf->d_audio);   buf->d_audio = nullptr; }
    if (buf->d_paramA)  { cudaFree(buf->d_paramA);  buf->d_paramA = nullptr; }
    if (buf->d_paramB)  { cudaFree(buf->d_paramB);  buf->d_paramB = nullptr; }
    buf->initialized = false;
}

//=============================================================================
// Run Sweep
//=============================================================================

void sweep_run(
    SweepBuffers* buf,
    const Formula& formula,
    const int* paramA,
    const int* paramB,
    int numGridPoints,
    int startT,
    cudaStream_t stream
) {
    if (!buf->initialized || numGridPoints > buf->maxGridPoints) {
        fprintf(stderr, "sweep_run: buffers not initialized or grid too large (%d > %d)\n",
                numGridPoints, buf->maxGridPoints);
        return;
    }

    // Upload formula and params
    cudaMemcpyAsync(buf->d_formula, &formula, sizeof(Formula), cudaMemcpyHostToDevice, stream);
    cudaMemcpyAsync(buf->d_paramA, paramA, numGridPoints * sizeof(int), cudaMemcpyHostToDevice, stream);
    cudaMemcpyAsync(buf->d_paramB, paramB, numGridPoints * sizeof(int), cudaMemcpyHostToDevice, stream);

    // Launch kernel: 2D grid (sample blocks x grid points)
    const int SAMPLES_PER_BLOCK = 256;
    int numSampleBlocks = (buf->samplesPerFormula + SAMPLES_PER_BLOCK - 1) / SAMPLES_PER_BLOCK;

    dim3 grid(numSampleBlocks, numGridPoints);
    dim3 block(SAMPLES_PER_BLOCK);

    paramSweepEvalKernel<<<grid, block, 0, stream>>>(
        buf->d_formula,
        buf->d_audio,
        buf->d_paramA,
        buf->d_paramB,
        numGridPoints,
        buf->samplesPerFormula,
        startT
    );

    cudaError_t err = cudaGetLastError();
    if (err != cudaSuccess) {
        fprintf(stderr, "sweep_run: kernel launch failed: %s\n", cudaGetErrorString(err));
    }
}

void sweep_copy_to_host(SweepBuffers* buf, uint8_t* h_audio, int numGridPoints) {
    size_t bytes = (size_t)numGridPoints * buf->samplesPerFormula;
    cudaMemcpy(h_audio, buf->d_audio, bytes, cudaMemcpyDeviceToHost);
}

//=============================================================================
// Grid Generation Helpers
//=============================================================================

void sweep_generate_grid(
    int* paramA, int* paramB,
    int gridA, int gridB,
    int rangeA_min, int rangeA_max,
    int rangeB_min, int rangeB_max
) {
    for (int i = 0; i < gridA; i++) {
        int a = (gridA > 1) ? rangeA_min + i * (rangeA_max - rangeA_min) / (gridA - 1) : rangeA_min;
        for (int j = 0; j < gridB; j++) {
            int b = (gridB > 1) ? rangeB_min + j * (rangeB_max - rangeB_min) / (gridB - 1) : rangeB_min;
            int idx = i * gridB + j;
            paramA[idx] = a;
            paramB[idx] = b;
        }
    }
}

void sweep_generate_1d(
    int* paramA, int* paramB,
    int numSteps,
    int rangeMin, int rangeMax,
    int otherValue,
    bool sweepA
) {
    for (int i = 0; i < numSteps; i++) {
        int val = (numSteps > 1) ? rangeMin + i * (rangeMax - rangeMin) / (numSteps - 1) : rangeMin;
        if (sweepA) {
            paramA[i] = val;
            paramB[i] = otherValue;
        } else {
            paramA[i] = otherValue;
            paramB[i] = val;
        }
    }
}
