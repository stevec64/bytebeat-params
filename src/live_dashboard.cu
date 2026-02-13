#include "live_dashboard.h"
#include "formula_utils.h"
#include <cstdio>
#include <cstring>
#include <cstdlib>
#include <sys/stat.h>

namespace params {

//=============================================================================
// JSON String Escape
//=============================================================================

static std::string json_esc(const char* s) {
    std::string out;
    while (*s) {
        if (*s == '"') out += "\\\"";
        else if (*s == '\\') out += "\\\\";
        else if (*s == '\n') out += "\\n";
        else out += *s;
        s++;
    }
    return out;
}

//=============================================================================
// Write State
//=============================================================================

static const char* STATE_PATH = "live_dashboard/live_state.json";
static const char* CONTROL_PATH = "live_dashboard/control.json";

void dashboard_write_state(
    const char* formula,
    const std::vector<ParamResult>& results,
    int selectedIndex,
    int currentA,
    int currentB,
    float currentNeural,
    const char* status
) {
    FILE* f = fopen(STATE_PATH, "w");
    if (!f) return;

    fprintf(f, "{\n");
    fprintf(f, "  \"status\": \"%s\",\n", status ? status : "idle");
    fprintf(f, "  \"formula\": \"%s\",\n", formula ? json_esc(formula).c_str() : "");
    fprintf(f, "  \"selectedIndex\": %d,\n", selectedIndex);
    fprintf(f, "  \"currentA\": %d,\n", currentA);
    fprintf(f, "  \"currentB\": %d,\n", currentB);
    fprintf(f, "  \"currentNeural\": %.4f,\n", currentNeural);
    fprintf(f, "  \"numResults\": %d\n", (int)results.size());
    fprintf(f, "}\n");
    fclose(f);
}

//=============================================================================
// Write Progress
//=============================================================================

void dashboard_write_progress(
    const char* formula,
    int current,
    int total,
    const char* currentExpr
) {
    FILE* f = fopen(STATE_PATH, "w");
    if (!f) return;

    fprintf(f, "{\n");
    fprintf(f, "  \"status\": \"searching\",\n");
    fprintf(f, "  \"formula\": \"%s\",\n", formula ? json_esc(formula).c_str() : "");
    fprintf(f, "  \"progress\": %d,\n", current);
    fprintf(f, "  \"progressTotal\": %d,\n", total);
    if (currentExpr) {
        fprintf(f, "  \"currentExpr\": \"%s\",\n", json_esc(currentExpr).c_str());
    }
    fprintf(f, "  \"progressPct\": %.1f\n", total > 0 ? (100.0f * current / total) : 0.0f);
    fprintf(f, "}\n");
    fclose(f);
}

//=============================================================================
// Write Batch Progress
//=============================================================================

void dashboard_write_batch_progress(
    const char* currentFormula,
    int current,
    int total
) {
    FILE* f = fopen(STATE_PATH, "w");
    if (!f) return;

    fprintf(f, "{\n");
    fprintf(f, "  \"status\": \"batch\",\n");
    fprintf(f, "  \"batchFormula\": \"%s\",\n", currentFormula ? json_esc(currentFormula).c_str() : "");
    fprintf(f, "  \"batchProgress\": %d,\n", current);
    fprintf(f, "  \"batchTotal\": %d,\n", total);
    fprintf(f, "  \"progressPct\": %.1f\n", total > 0 ? (100.0f * current / total) : 0.0f);
    fprintf(f, "}\n");
    fclose(f);
}

//=============================================================================
// Read Control
//=============================================================================

DashboardControl dashboard_read_control() {
    DashboardControl ctrl;
    ctrl.hasCommand = false;
    ctrl.paramA = 0;
    ctrl.paramB = 0;
    ctrl.selectedIndex = -1;

    FILE* f = fopen(CONTROL_PATH, "r");
    if (!f) return ctrl;

    fseek(f, 0, SEEK_END);
    long size = ftell(f);
    fseek(f, 0, SEEK_SET);

    if (size <= 0) { fclose(f); return ctrl; }

    char* buf = (char*)malloc(size + 1);
    fread(buf, 1, size, f);
    buf[size] = '\0';
    fclose(f);

    // Simple JSON field extraction
    auto extract_string = [](const char* json, const char* key) -> std::string {
        char pattern[64];
        snprintf(pattern, sizeof(pattern), "\"%s\"", key);
        const char* pos = strstr(json, pattern);
        if (!pos) return "";
        pos += strlen(pattern);
        while (*pos == ' ' || *pos == ':' || *pos == '\t') pos++;
        if (*pos == '"') {
            pos++;
            const char* start = pos;
            while (*pos && *pos != '"') {
                if (*pos == '\\') pos++;
                pos++;
            }
            return std::string(start, pos - start);
        }
        return "";
    };

    auto extract_int = [](const char* json, const char* key) -> int {
        char pattern[64];
        snprintf(pattern, sizeof(pattern), "\"%s\"", key);
        const char* pos = strstr(json, pattern);
        if (!pos) return 0;
        pos += strlen(pattern);
        while (*pos == ' ' || *pos == ':' || *pos == '\t') pos++;
        return atoi(pos);
    };

    ctrl.command = extract_string(buf, "command");
    ctrl.hasCommand = !ctrl.command.empty();
    ctrl.formula = extract_string(buf, "formula");
    ctrl.paramA = extract_int(buf, "paramA");
    ctrl.paramB = extract_int(buf, "paramB");
    ctrl.selectedIndex = extract_int(buf, "selectedIndex");

    free(buf);

    // Delete the control file after reading to prevent re-processing
    remove(CONTROL_PATH);

    return ctrl;
}

} // namespace params
