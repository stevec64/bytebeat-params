#include "formula_parser.h"
#include "formula_utils.h"
#include <cstring>
#include <cstdio>

//=============================================================================
// Recursive Descent Parser: Expression String -> RPN Formula
//
// Precedence (lowest to highest):
//   |  (bitwise OR)
//   ^  (bitwise XOR)
//   &  (bitwise AND)
//   << >>  (shifts)
//   + -  (add/sub)
//   * / %  (mul/div/mod)
//   unary - ~  (prefix operators)
//   primary: t, a, b, number, (expr)
//=============================================================================

struct Parser {
    const char* input;
    const char* pos;
    Formula formula;
    bool error;
    char errorMsg[256];

    void init(const char* expr) {
        input = expr;
        pos = expr;
        formula.length = 0;
        error = false;
        errorMsg[0] = '\0';
    }

    void setError(const char* msg) {
        if (!error) {
            error = true;
            snprintf(errorMsg, sizeof(errorMsg), "%s", msg);
        }
    }

    void emit(int token) {
        if (error) return;
        if (formula.length >= MAX_TOKENS) {
            setError("Formula too long (max 64 tokens)");
            return;
        }
        formula.tokens[formula.length++] = token;
    }

    void skipWhitespace() {
        while (*pos == ' ' || *pos == '\t' || *pos == '\n' || *pos == '\r') pos++;
    }

    // Parse an integer constant (decimal or hex)
    int parseNumber() {
        int val = 0;

        if (*pos == '0' && (*(pos + 1) == 'x' || *(pos + 1) == 'X')) {
            // Hex
            pos += 2;
            if (!((*pos >= '0' && *pos <= '9') ||
                  (*pos >= 'a' && *pos <= 'f') ||
                  (*pos >= 'A' && *pos <= 'F'))) {
                setError("Expected hex digit after 0x");
                return 0;
            }
            while ((*pos >= '0' && *pos <= '9') ||
                   (*pos >= 'a' && *pos <= 'f') ||
                   (*pos >= 'A' && *pos <= 'F')) {
                if (*pos >= '0' && *pos <= '9')
                    val = val * 16 + (*pos - '0');
                else if (*pos >= 'a' && *pos <= 'f')
                    val = val * 16 + (*pos - 'a' + 10);
                else
                    val = val * 16 + (*pos - 'A' + 10);
                pos++;
            }
        } else {
            // Decimal
            while (*pos >= '0' && *pos <= '9') {
                val = val * 10 + (*pos - '0');
                pos++;
            }
        }

        return val;
    }

    // Emit a constant value token, mapping large values to extended constants
    void emitConstant(int val) {
        if (val >= 0 && val < EXTENDED_CONST_BASE) {
            emit(MAKE_VALUE_TOKEN(val));
        } else {
            // Try extended constant lookup
            int extIdx = find_extended_constant(val);
            if (extIdx >= 0) {
                emit(MAKE_VALUE_TOKEN(extIdx));
            } else {
                // Value doesn't fit in token encoding — use raw value clamped
                // For now, emit raw (may lose precision for very large values)
                if (val >= 0 && val <= 0xFFFC) {
                    emit(MAKE_VALUE_TOKEN(val));
                } else {
                    // Try to find closest extended constant
                    setError("Constant too large for token encoding");
                }
            }
        }
    }

    //=========================================================================
    // Grammar rules — each emits RPN tokens to formula
    //=========================================================================

    void parsePrimary() {
        skipWhitespace();
        if (error) return;

        if (*pos == '(') {
            pos++;
            parseOr();
            skipWhitespace();
            if (*pos == ')') {
                pos++;
            } else {
                setError("Expected closing ')'");
            }
            return;
        }

        if (*pos == 't' && !isalnum(*(pos + 1))) {
            pos++;
            emit(MAKE_T_TOKEN());
            return;
        }

        if (*pos == 'a' && !isalnum(*(pos + 1))) {
            pos++;
            emit(MAKE_A_TOKEN());
            return;
        }

        if (*pos == 'b' && !isalnum(*(pos + 1))) {
            pos++;
            emit(MAKE_B_TOKEN());
            return;
        }

        // Unary minus
        if (*pos == '-') {
            pos++;
            parsePrimary();
            emit(MAKE_OP_TOKEN(OP_NEG));
            return;
        }

        // Bitwise NOT
        if (*pos == '~') {
            pos++;
            parsePrimary();
            emit(MAKE_OP_TOKEN(OP_NOT));
            return;
        }

        // Number
        if (*pos >= '0' && *pos <= '9') {
            int val = parseNumber();
            emitConstant(val);
            return;
        }

        char msg[128];
        snprintf(msg, sizeof(msg), "Unexpected character '%c' at position %d",
                 *pos ? *pos : '?', (int)(pos - input));
        setError(msg);
    }

    void parseMulDiv() {
        parsePrimary();

        while (!error) {
            skipWhitespace();
            if (*pos == '*') {
                pos++;
                parsePrimary();
                emit(MAKE_OP_TOKEN(OP_MUL));
            } else if (*pos == '/' && *(pos + 1) != '/') {
                pos++;
                parsePrimary();
                emit(MAKE_OP_TOKEN(OP_DIV));
            } else if (*pos == '%') {
                pos++;
                parsePrimary();
                emit(MAKE_OP_TOKEN(OP_MOD));
            } else {
                break;
            }
        }
    }

    void parseAddSub() {
        parseMulDiv();

        while (!error) {
            skipWhitespace();
            if (*pos == '+') {
                pos++;
                parseMulDiv();
                emit(MAKE_OP_TOKEN(OP_ADD));
            } else if (*pos == '-') {
                // Disambiguate: is this binary subtract or start of next expression?
                // Binary subtract if we already have a value on our conceptual stack
                pos++;
                parseMulDiv();
                emit(MAKE_OP_TOKEN(OP_SUB));
            } else {
                break;
            }
        }
    }

    void parseShift() {
        parseAddSub();

        while (!error) {
            skipWhitespace();
            if (*pos == '>' && *(pos + 1) == '>') {
                pos += 2;
                parseAddSub();
                emit(MAKE_OP_TOKEN(OP_SHR));
            } else if (*pos == '<' && *(pos + 1) == '<') {
                pos += 2;
                parseAddSub();
                emit(MAKE_OP_TOKEN(OP_SHL));
            } else {
                break;
            }
        }
    }

    void parseAnd() {
        parseShift();

        while (!error) {
            skipWhitespace();
            if (*pos == '&' && *(pos + 1) != '&') {
                pos++;
                parseShift();
                emit(MAKE_OP_TOKEN(OP_AND));
            } else {
                break;
            }
        }
    }

    void parseXor() {
        parseAnd();

        while (!error) {
            skipWhitespace();
            if (*pos == '^') {
                pos++;
                parseAnd();
                emit(MAKE_OP_TOKEN(OP_XOR));
            } else {
                break;
            }
        }
    }

    void parseOr() {
        parseXor();

        while (!error) {
            skipWhitespace();
            if (*pos == '|' && *(pos + 1) != '|') {
                pos++;
                parseXor();
                emit(MAKE_OP_TOKEN(OP_OR));
            } else {
                break;
            }
        }
    }
};

//=============================================================================
// Public API
//=============================================================================

ParseResult parse_expression(const char* expr) {
    ParseResult result;
    memset(&result, 0, sizeof(result));

    if (!expr || !*expr) {
        result.success = false;
        snprintf(result.error, sizeof(result.error), "Empty expression");
        result.errorPos = 0;
        return result;
    }

    Parser p;
    p.init(expr);
    p.parseOr();

    if (!p.error) {
        p.skipWhitespace();
        if (*p.pos != '\0') {
            char msg[128];
            snprintf(msg, sizeof(msg), "Unexpected character '%c' at position %d",
                     *p.pos, (int)(p.pos - p.input));
            p.setError(msg);
        }
    }

    if (p.error) {
        result.success = false;
        strncpy(result.error, p.errorMsg, sizeof(result.error) - 1);
        result.errorPos = (int)(p.pos - p.input);
        return result;
    }

    // Validate the formula
    if (!formula_is_valid(&p.formula)) {
        result.success = false;
        snprintf(result.error, sizeof(result.error), "Invalid RPN formula (stack error)");
        result.errorPos = 0;
        return result;
    }

    result.formula = p.formula;
    result.success = true;
    return result;
}
