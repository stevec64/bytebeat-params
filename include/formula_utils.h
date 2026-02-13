#ifndef FORMULA_UTILS_H
#define FORMULA_UTILS_H

#include "bytebeat_types.h"

//=============================================================================
// Formula Utility Functions
//=============================================================================

// Convert a formula to human-readable infix notation
// Handles t, a, b, constants, extended constants, and all operators
int formula_to_string(const Formula* f, char* buf, int bufsize);

// Validate that a formula has correct RPN structure
bool formula_is_valid(const Formula* f);

// Get the stack depth after evaluating a formula
int formula_stack_depth(const Formula* f);

// Print a formula to stdout
void formula_print(const Formula* f);

// Print a formula's raw tokens
void formula_print_tokens(const Formula* f);

#endif // FORMULA_UTILS_H
