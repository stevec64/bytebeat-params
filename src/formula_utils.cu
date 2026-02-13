#include "formula_utils.h"
#include <cstdio>
#include <cstring>

//=============================================================================
// Operator Precedence
//=============================================================================

static int get_precedence(int op) {
    switch (op) {
        case OP_NEG:
        case OP_NOT:
            return 10;
        case OP_MUL:
        case OP_DIV:
        case OP_MOD:
            return 5;
        case OP_ADD:
        case OP_SUB:
            return 4;
        case OP_SHL:
        case OP_SHR:
            return 3;
        case OP_AND:
            return 2;
        case OP_XOR:
            return 1;
        case OP_OR:
            return 0;
        default:
            return -1;
    }
}

//=============================================================================
// RPN to Infix Conversion
//=============================================================================

struct ExprNode {
    char str[256];
    int precedence;
};

int formula_to_string(const Formula* f, char* buf, int bufsize) {
    if (!f || !buf || bufsize < 1) return 0;

    if (!formula_is_valid(f)) {
        strncpy(buf, "INVALID", bufsize - 1);
        buf[bufsize - 1] = '\0';
        return (int)strlen(buf);
    }

    if (f->length == 0) {
        strncpy(buf, "(empty)", bufsize - 1);
        buf[bufsize - 1] = '\0';
        return (int)strlen(buf);
    }

    ExprNode stack[MAX_STACK_DEPTH];
    int sp = 0;

    for (int i = 0; i < f->length; i++) {
        int token = f->tokens[i];
        int type = GET_TOKEN_TYPE(token);
        int data = GET_TOKEN_DATA(token);

        if (type == TOKEN_VALUE) {
            if (sp >= MAX_STACK_DEPTH) {
                strncpy(buf, "STACK_OVERFLOW", bufsize - 1);
                buf[bufsize - 1] = '\0';
                return (int)strlen(buf);
            }

            if (data == VALUE_T) {
                snprintf(stack[sp].str, sizeof(stack[sp].str), "t");
            } else if (data == VALUE_A) {
                snprintf(stack[sp].str, sizeof(stack[sp].str), "a");
            } else if (data == VALUE_B) {
                snprintf(stack[sp].str, sizeof(stack[sp].str), "b");
            } else {
                int val = resolve_constant_host(data);
                snprintf(stack[sp].str, sizeof(stack[sp].str), "%d", val);
            }
            stack[sp].precedence = 100;
            sp++;
        } else if (type == TOKEN_OPERATOR && data >= OP_NEG) {
            if (sp < 1) {
                strncpy(buf, "STACK_UNDERFLOW", bufsize - 1);
                buf[bufsize - 1] = '\0';
                return (int)strlen(buf);
            }

            ExprNode operand = stack[--sp];
            int op_prec = get_precedence(data);
            const char* prefix = (data == OP_NEG) ? "-" : "~";

            if (operand.precedence < op_prec) {
                snprintf(stack[sp].str, sizeof(stack[sp].str), "%s(%s)", prefix, operand.str);
            } else {
                snprintf(stack[sp].str, sizeof(stack[sp].str), "%s%s", prefix, operand.str);
            }
            stack[sp].precedence = op_prec;
            sp++;
        } else if (type == TOKEN_OPERATOR) {
            if (sp < 2) {
                strncpy(buf, "STACK_UNDERFLOW", bufsize - 1);
                buf[bufsize - 1] = '\0';
                return (int)strlen(buf);
            }

            ExprNode right = stack[--sp];
            ExprNode left = stack[--sp];

            int op_prec = get_precedence(data);
            const char* op_str = (data < OP_COUNT) ? OPERATOR_NAMES[data] : "?";

            char left_str[256];
            char right_str[256];

            if (left.precedence < op_prec) {
                snprintf(left_str, sizeof(left_str), "(%s)", left.str);
            } else {
                strncpy(left_str, left.str, sizeof(left_str) - 1);
                left_str[sizeof(left_str) - 1] = '\0';
            }

            if (right.precedence <= op_prec) {
                snprintf(right_str, sizeof(right_str), "(%s)", right.str);
            } else {
                strncpy(right_str, right.str, sizeof(right_str) - 1);
                right_str[sizeof(right_str) - 1] = '\0';
            }

            snprintf(stack[sp].str, sizeof(stack[sp].str), "%s %s %s",
                     left_str, op_str, right_str);
            stack[sp].precedence = op_prec;
            sp++;
        }
    }

    if (sp != 1) {
        strncpy(buf, "INVALID_RESULT", bufsize - 1);
        buf[bufsize - 1] = '\0';
        return (int)strlen(buf);
    }

    strncpy(buf, stack[0].str, bufsize - 1);
    buf[bufsize - 1] = '\0';
    return (int)strlen(buf);
}

//=============================================================================
// Validation
//=============================================================================

int formula_stack_depth(const Formula* f) {
    if (!f) return -1;
    int depth = 0;

    for (int i = 0; i < f->length; i++) {
        int token = f->tokens[i];
        int type = GET_TOKEN_TYPE(token);

        if (type == TOKEN_VALUE) {
            depth++;
            if (depth > MAX_STACK_DEPTH) return -1;
        } else if (type == TOKEN_OPERATOR) {
            int arity = op_arity(GET_TOKEN_DATA(token));
            if (depth < arity) return -1;
            depth -= (arity - 1);
        }
    }

    return depth;
}

bool formula_is_valid(const Formula* f) {
    if (!f) return false;
    if (f->length <= 0 || f->length > MAX_TOKENS) return false;
    return formula_stack_depth(f) == 1;
}

//=============================================================================
// Debug Output
//=============================================================================

void formula_print(const Formula* f) {
    char buf[1024];
    formula_to_string(f, buf, sizeof(buf));
    printf("%s\n", buf);
}

void formula_print_tokens(const Formula* f) {
    if (!f) {
        printf("(null formula)\n");
        return;
    }

    printf("Formula [%d tokens]: ", f->length);
    for (int i = 0; i < f->length; i++) {
        int token = f->tokens[i];
        int type = GET_TOKEN_TYPE(token);
        int data = GET_TOKEN_DATA(token);

        if (type == TOKEN_VALUE) {
            if (data == VALUE_T) printf("t ");
            else if (data == VALUE_A) printf("a ");
            else if (data == VALUE_B) printf("b ");
            else printf("%d ", resolve_constant_host(data));
        } else if (type == TOKEN_OPERATOR) {
            printf("%s ", (data < OP_COUNT) ? OPERATOR_NAMES[data] : "?");
        } else {
            printf("?? ");
        }
    }
    printf("\n");
}
