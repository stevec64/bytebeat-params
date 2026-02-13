#ifndef BYTEBEAT_TYPES_H
#define BYTEBEAT_TYPES_H

#include <cstdint>

//=============================================================================
// ByteBeat Params - Core Types and Constants
// Adapted from bytebeat-gpu with parameter token support (a, b)
//=============================================================================

// Formula constraints
#define MAX_TOKENS      64      // Maximum tokens per formula
#define MAX_STACK_DEPTH 32      // Maximum RPN evaluation stack depth
#define SAMPLE_RATE     8000    // Standard ByteBeat sample rate (Hz)

// Token encoding (32-bit integer):
// - Bits 31-16: Token type (0=Value, 1=Operator)
// - Bits 15-0:  Data (operator ID or value)
#define TOKEN_TYPE_SHIFT 16
#define TOKEN_DATA_MASK  0xFFFF

// Token types
#define TOKEN_VALUE     0
#define TOKEN_OPERATOR  1

// Special value markers
#define VALUE_T         0xFFFF  // Time variable 't'
#define VALUE_A         0xFFFE  // Parameter 'a'
#define VALUE_B         0xFFFD  // Parameter 'b'

//=============================================================================
// Extended Constants
//=============================================================================
// Token values 224-255 are remapped to musically useful large constants.

#define EXTENDED_CONST_BASE 224
#define NUM_EXTENDED_CONSTS 32

// Host-side lookup table
static const int EXTENDED_CONSTANTS[NUM_EXTENDED_CONSTS] = {
    256, 512, 1024, 2048, 4096, 8192, 16384, 32768,  // Powers of 2
    300, 400, 500, 600, 800,                           // Short melodic periods
    1000, 1200, 1500, 2000, 2500,                      // Medium periods
    3000, 4000, 5000, 6000,                            // Long periods
    8000, 10000, 12000, 16000, 24000, 32000,           // Large periods
    44100, 48000,                                       // Sample rates
    100, 255                                            // Utility
};

// Resolve a token data value to its actual integer constant (host-side)
inline int resolve_constant_host(int data) {
    if (data >= EXTENDED_CONST_BASE && data < EXTENDED_CONST_BASE + NUM_EXTENDED_CONSTS) {
        return EXTENDED_CONSTANTS[data - EXTENDED_CONST_BASE];
    }
    return data;
}

// Find the extended constant index for a given value, or -1 if not found
inline int find_extended_constant(int value) {
    for (int i = 0; i < NUM_EXTENDED_CONSTS; i++) {
        if (EXTENDED_CONSTANTS[i] == value) {
            return EXTENDED_CONST_BASE + i;
        }
    }
    return -1;
}

// Operators
enum Operator {
    // Binary operators (arity 2)
    OP_ADD = 0,     // +
    OP_SUB,         // -
    OP_MUL,         // *
    OP_DIV,         // /
    OP_MOD,         // %
    OP_AND,         // &
    OP_OR,          // |
    OP_XOR,         // ^
    OP_SHR,         // >>
    OP_SHL,         // <<
    OP_BINARY_COUNT,// = 10

    // Unary operators (arity 1)
    OP_NEG = OP_BINARY_COUNT,  // -x
    OP_NOT,                     // ~x

    OP_COUNT        // = 12
};

// Return the arity of an operator
__host__ __device__ inline int op_arity(int op) {
    if (op >= OP_NEG && op < OP_COUNT) return 1;
    return 2;
}

// Operator names for display
static const char* OPERATOR_NAMES[] = {
    "+", "-", "*", "/", "%", "&", "|", "^", ">>", "<<", "NEG", "~"
};

//=============================================================================
// Formula Structure
//=============================================================================

struct Formula {
    int tokens[MAX_TOKENS];     // RPN token sequence
    int length;                 // Number of active tokens
};

//=============================================================================
// Token Macros
//=============================================================================

#define MAKE_TOKEN(type, data) \
    (((type) << TOKEN_TYPE_SHIFT) | ((data) & TOKEN_DATA_MASK))

#define GET_TOKEN_TYPE(token) \
    (((token) >> TOKEN_TYPE_SHIFT) & TOKEN_DATA_MASK)

#define GET_TOKEN_DATA(token) \
    ((token) & TOKEN_DATA_MASK)

// Create specific token types
#define MAKE_VALUE_TOKEN(val)   MAKE_TOKEN(TOKEN_VALUE, val)
#define MAKE_OP_TOKEN(op)       MAKE_TOKEN(TOKEN_OPERATOR, op)
#define MAKE_T_TOKEN()          MAKE_VALUE_TOKEN(VALUE_T)
#define MAKE_A_TOKEN()          MAKE_VALUE_TOKEN(VALUE_A)
#define MAKE_B_TOKEN()          MAKE_VALUE_TOKEN(VALUE_B)

// Check token type
#define IS_VALUE_TOKEN(token)    (GET_TOKEN_TYPE(token) == TOKEN_VALUE)
#define IS_OPERATOR_TOKEN(token) (GET_TOKEN_TYPE(token) == TOKEN_OPERATOR)
#define IS_T_TOKEN(token)        (IS_VALUE_TOKEN(token) && GET_TOKEN_DATA(token) == VALUE_T)
#define IS_A_TOKEN(token)        (IS_VALUE_TOKEN(token) && GET_TOKEN_DATA(token) == VALUE_A)
#define IS_B_TOKEN(token)        (IS_VALUE_TOKEN(token) && GET_TOKEN_DATA(token) == VALUE_B)
#define IS_PARAM_TOKEN(token)    (IS_A_TOKEN(token) || IS_B_TOKEN(token))

#endif // BYTEBEAT_TYPES_H
