#ifndef PARAM_SWEEP_H
#define PARAM_SWEEP_H

#include "bytebeat_types.h"
#include "param_types.h"
#include <cuda_runtime.h>

//=============================================================================
// Host-side Parameter Sweep Orchestration
//=============================================================================

struct SweepBuffers {
    Formula* d_formula;     // Single formula on device
    uint8_t* d_audio;      // [maxGridPoints * samplesPerFormula]
    int* d_paramA;          // [maxGridPoints]
    int* d_paramB;          // [maxGridPoints]

    int maxGridPoints;
    int samplesPerFormula;
    bool initialized;
};

// Initialize sweep buffers
void sweep_init(SweepBuffers* buf, int maxGridPoints, int samplesPerFormula);

// Free sweep buffers
void sweep_free(SweepBuffers* buf);

// Run parameter sweep: evaluate formula at all (a,b) grid points
// Returns audio data on device (d_audio)
// Host-allocated paramA/paramB arrays are uploaded to device
void sweep_run(
    SweepBuffers* buf,
    const Formula& formula,
    const int* paramA,      // [numGridPoints] host array
    const int* paramB,      // [numGridPoints] host array
    int numGridPoints,
    int startT = 0,
    cudaStream_t stream = 0
);

// Copy audio results back to host
// h_audio must be pre-allocated: [numGridPoints * samplesPerFormula]
void sweep_copy_to_host(SweepBuffers* buf, uint8_t* h_audio, int numGridPoints);

// Generate 2D grid of (a,b) parameter values
// paramA[i*gridB + j] = rangeA_min + i * stepA
// paramB[i*gridB + j] = rangeB_min + j * stepB
void sweep_generate_grid(
    int* paramA, int* paramB,
    int gridA, int gridB,
    int rangeA_min, int rangeA_max,
    int rangeB_min, int rangeB_max
);

// Generate 1D sweep along one axis (hold other axis at constant)
void sweep_generate_1d(
    int* paramA, int* paramB,
    int numSteps,
    int rangeMin, int rangeMax,
    int otherValue,
    bool sweepA  // true = sweep A axis, false = sweep B axis
);

#endif // PARAM_SWEEP_H
