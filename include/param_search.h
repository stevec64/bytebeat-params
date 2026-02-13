#ifndef PARAM_SEARCH_H
#define PARAM_SEARCH_H

#include "param_types.h"
#include <vector>

//=============================================================================
// Parameter Search Algorithm
//=============================================================================

// Find candidate token positions for parameterization (constants and optionally t)
std::vector<int> find_candidate_positions(const Formula& f, bool includeT = false);

// Auto-detect parameter range based on operator context
void auto_detect_range(const Formula& f, int tokenIndex, int& rangeMin, int& rangeMax);

// Enumerate all possible parameterizations (1-param and 2-param combinations)
std::vector<ParamConfig> enumerate_parameterizations(
    const Formula& f,
    const std::vector<int>& candidates,
    int maxParams = 2
);

// Run the full parameter search pipeline on a single formula
// Returns top N results sorted by combined score
std::vector<ParamResult> search_parameterizations(
    const Formula& f,
    const ParamSearchConfig& config
);

#endif // PARAM_SEARCH_H
