#ifndef PARAM_TYPES_H
#define PARAM_TYPES_H

#include "bytebeat_types.h"

//=============================================================================
// Parameter Search Types
//=============================================================================

// A single parameter slot in a formula
struct ParamSlot {
    int tokenIndex;         // Index into Formula::tokens
    int originalValue;      // Original constant value at this position
    int rangeMin;           // Minimum parameter value
    int rangeMax;           // Maximum parameter value
    char name;              // 'a' or 'b'
};

// A parameterization configuration (1-2 parameter slots)
struct ParamConfig {
    Formula formula;        // Formula with param tokens substituted
    ParamSlot slots[2];     // Up to 2 parameter slots
    int numSlots;           // 1 or 2
};

// Search configuration
struct ParamSearchConfig {
    int gridSize;           // Grid resolution per axis (default 64)
    int maxParams;          // Max parameters (1 or 2)
    float neuralThreshold;  // Min neural score to pass (default 0.3)
    int topN;               // Number of top results to keep (default 10)
    bool includeT;          // Allow replacing 't' with a parameter
    int samplesPerFormula;  // Audio samples to generate (default 8000*8 = 64000)
};

// Scores for a single parameterization
struct ParamScores {
    float smoothnessA;      // Smoothness along axis A
    float smoothnessB;      // Smoothness along axis B (0 if 1-param)
    float smoothness;       // Combined smoothness (geometric mean)
    float maxCliff;         // Largest spectral jump between adjacent params
    float varianceA;        // Spectral variance along axis A
    float varianceB;        // Spectral variance along axis B
    float variance;         // Combined variance (geometric mean)
    float minNeural;        // Minimum neural score across grid
    float meanNeural;       // Mean neural score across grid
    float passFraction;     // Fraction of grid points above neural threshold
    float combined;         // Final combined score
};

// Complete result for a parameterization
struct ParamResult {
    ParamConfig config;
    ParamScores scores;
    int rank;

    // Quality grid for visualization (heap-allocated)
    float* qualityGrid;     // [gridSizeA * gridSizeB] or NULL
    int gridSizeA;
    int gridSizeB;
};

// Default search config
inline ParamSearchConfig default_search_config() {
    ParamSearchConfig cfg;
    cfg.gridSize = 64;
    cfg.maxParams = 2;
    cfg.neuralThreshold = 0.3f;
    cfg.topN = 10;
    cfg.includeT = false;
    cfg.samplesPerFormula = 8000 * 8;  // 8 seconds at 8kHz
    return cfg;
}

#endif // PARAM_TYPES_H
