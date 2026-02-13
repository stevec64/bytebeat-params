#include "formula_eval.h"
#include <cstdio>

//=============================================================================
// Extended Constants - Device Lookup Table
//=============================================================================

__device__ __constant__ int d_extendedConstants[NUM_EXTENDED_CONSTS] = {
    256, 512, 1024, 2048, 4096, 8192, 16384, 32768,  // Powers of 2
    300, 400, 500, 600, 800,                           // Short melodic periods
    1000, 1200, 1500, 2000, 2500,                      // Medium periods
    3000, 4000, 5000, 6000,                            // Long periods
    8000, 10000, 12000, 16000, 24000, 32000,           // Large periods
    44100, 48000,                                       // Sample rates
    100, 255                                            // Utility
};

__device__ __forceinline__ int resolve_constant(int data) {
    if (data >= EXTENDED_CONST_BASE) {
        int idx = data - EXTENDED_CONST_BASE;
        if (idx < NUM_EXTENDED_CONSTS) {
            return d_extendedConstants[idx];
        }
    }
    return data;
}

//=============================================================================
// Device Function: Evaluate Formula with Parameters a, b
//=============================================================================

__device__ int evaluate_formula_params(const Formula* formula, int t, int a, int b, int* stack) {
    int sp = 0;

    for (int i = 0; i < formula->length; i++) {
        int token = formula->tokens[i];
        int type = GET_TOKEN_TYPE(token);
        int data = GET_TOKEN_DATA(token);

        if (type == TOKEN_VALUE) {
            if (sp >= MAX_STACK_DEPTH) return 0;

            if (data == VALUE_T) {
                stack[sp++] = t;
            } else if (data == VALUE_A) {
                stack[sp++] = a;
            } else if (data == VALUE_B) {
                stack[sp++] = b;
            } else {
                stack[sp++] = resolve_constant(data);
            }
        } else if (data >= OP_NEG) {
            // Unary operator
            if (sp < 1) return 0;
            int val = stack[sp - 1];
            stack[sp - 1] = (data == OP_NEG) ? -val : ~val;
        } else {
            // Binary operator
            if (sp < 2) return 0;

            int rhs = stack[--sp];
            int lhs = stack[--sp];
            int result;

            switch (data) {
                case OP_ADD: result = lhs + rhs; break;
                case OP_SUB: result = lhs - rhs; break;
                case OP_MUL: result = lhs * rhs; break;
                case OP_DIV: result = (rhs != 0) ? (lhs / rhs) : 0; break;
                case OP_MOD: result = (rhs != 0) ? (lhs % rhs) : 0; break;
                case OP_AND: result = lhs & rhs; break;
                case OP_OR:  result = lhs | rhs; break;
                case OP_XOR: result = lhs ^ rhs; break;
                case OP_SHR: result = lhs >> (rhs & 31); break;
                case OP_SHL: result = lhs << (rhs & 31); break;
                default:     result = 0;
            }

            stack[sp++] = result;
        }
    }

    return (sp == 1) ? stack[0] : 0;
}

//=============================================================================
// Kernel: Parameter Sweep Evaluation (Sample-Parallel)
//=============================================================================

#define SAMPLES_PER_BLOCK 256

__global__ void paramSweepEvalKernel(
    const Formula* d_formula,
    uint8_t* d_audio,
    const int* d_paramA,
    const int* d_paramB,
    int numGridPoints,
    int samplesPerFormula,
    int startT
) {
    // 2D grid: blockIdx.x = sample block, blockIdx.y = grid point
    int gridIdx = blockIdx.y;
    int sampleIdx = blockIdx.x * SAMPLES_PER_BLOCK + threadIdx.x;

    if (gridIdx >= numGridPoints || sampleIdx >= samplesPerFormula) return;

    // Transposed shared memory stacks for zero bank conflicts
    __shared__ int sharedStacks[MAX_STACK_DEPTH][SAMPLES_PER_BLOCK];

    int t = startT + sampleIdx;
    int a = d_paramA[gridIdx];
    int b = d_paramB[gridIdx];

    // Evaluate using strided shared memory
    int sp = 0;
    int* stackBase = &sharedStacks[0][threadIdx.x];
    const int stride = SAMPLES_PER_BLOCK;

    for (int i = 0; i < d_formula->length; i++) {
        int token = d_formula->tokens[i];
        int type = GET_TOKEN_TYPE(token);
        int data = GET_TOKEN_DATA(token);

        if (type == TOKEN_VALUE) {
            if (sp >= MAX_STACK_DEPTH) { sp = -1; break; }
            int val;
            if (data == VALUE_T) val = t;
            else if (data == VALUE_A) val = a;
            else if (data == VALUE_B) val = b;
            else val = resolve_constant(data);
            stackBase[sp * stride] = val;
            sp++;
        } else if (data >= OP_NEG) {
            if (sp < 1) { sp = -1; break; }
            int val = stackBase[(sp - 1) * stride];
            stackBase[(sp - 1) * stride] = (data == OP_NEG) ? -val : ~val;
        } else {
            if (sp < 2) { sp = -1; break; }
            sp--;
            int rhs = stackBase[sp * stride];
            sp--;
            int lhs = stackBase[sp * stride];
            int result;
            switch (data) {
                case OP_ADD: result = lhs + rhs; break;
                case OP_SUB: result = lhs - rhs; break;
                case OP_MUL: result = lhs * rhs; break;
                case OP_DIV: result = (rhs != 0) ? (lhs / rhs) : 0; break;
                case OP_MOD: result = (rhs != 0) ? (lhs % rhs) : 0; break;
                case OP_AND: result = lhs & rhs; break;
                case OP_OR:  result = lhs | rhs; break;
                case OP_XOR: result = lhs ^ rhs; break;
                case OP_SHR: result = lhs >> (rhs & 31); break;
                case OP_SHL: result = lhs << (rhs & 31); break;
                default:     result = 0;
            }
            stackBase[sp * stride] = result;
            sp++;
        }
    }

    int result = (sp == 1) ? stackBase[0] : 0;

    // Write output
    size_t outIdx = (size_t)gridIdx * samplesPerFormula + sampleIdx;
    d_audio[outIdx] = (uint8_t)(result & 0xFF);
}
