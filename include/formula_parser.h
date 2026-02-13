#ifndef FORMULA_PARSER_H
#define FORMULA_PARSER_H

#include "bytebeat_types.h"

//=============================================================================
// Expression Parser: string -> RPN Formula
//=============================================================================

struct ParseResult {
    Formula formula;
    bool success;
    char error[256];
    int errorPos;       // Position in input where error occurred
};

// Parse an expression string into RPN Formula
// Supports: t, a, b, integers (decimal/hex), +, -, *, /, %, &, |, ^, >>, <<, unary -, ~, ()
ParseResult parse_expression(const char* expr);

#endif // FORMULA_PARSER_H
