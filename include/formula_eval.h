#ifndef FORMULA_EVAL_H
#define FORMULA_EVAL_H

#include "bytebeat_types.h"
#include <cuda_runtime.h>

//=============================================================================
// Formula Evaluation with Parameter Support
//=============================================================================

// Evaluate a single formula with parameter values a and b
// Returns the integer result (caller masks to uint8_t for audio)
__device__ int evaluate_formula_params(const Formula* formula, int t, int a, int b, int* stack);

// Kernel: evaluate a single formula at multiple (a,b,t) points
// Grid: blockIdx.x = sample block, blockIdx.y = grid point index
__global__ void paramSweepEvalKernel(
    const Formula* d_formula,       // Single formula
    uint8_t* d_audio,               // [numGridPoints * samplesPerFormula]
    const int* d_paramA,            // [numGridPoints]
    const int* d_paramB,            // [numGridPoints]
    int numGridPoints,
    int samplesPerFormula,
    int startT
);

#endif // FORMULA_EVAL_H
