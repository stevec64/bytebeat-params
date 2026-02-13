#ifndef LIVE_DASHBOARD_H
#define LIVE_DASHBOARD_H

#include "param_types.h"
#include <string>
#include <vector>

//=============================================================================
// Live Dashboard State I/O (file-based JSON protocol)
//=============================================================================

namespace params {

// Write search state to live_dashboard/live_state.json
void dashboard_write_state(
    const char* formula,
    const std::vector<ParamResult>& results,
    int selectedIndex,
    int currentA,
    int currentB,
    float currentNeural,
    const char* status  // "idle", "searching", "playing"
);

// Write search progress to live_dashboard/live_state.json
void dashboard_write_progress(
    const char* formula,
    int current,        // Current parameterization index (0-based)
    int total,          // Total parameterizations to evaluate
    const char* currentExpr  // Expression being evaluated (or nullptr)
);

// Write batch search progress to live_dashboard/live_state.json
void dashboard_write_batch_progress(
    const char* currentFormula,
    int current,        // Current formula index (1-based)
    int total           // Total formulas
);

// Read control commands from live_dashboard/control.json
struct DashboardControl {
    bool hasCommand;
    std::string command;    // "search", "set-params", "set-formula", "select"
    std::string formula;
    int paramA;
    int paramB;
    int selectedIndex;
};

DashboardControl dashboard_read_control();

} // namespace params

#endif // LIVE_DASHBOARD_H
