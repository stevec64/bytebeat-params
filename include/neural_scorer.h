#ifndef NEURAL_SCORER_H
#define NEURAL_SCORER_H

#include <cuda_runtime.h>
#include <string>

#ifdef ENABLE_NEURAL
#include <NvInfer.h>
#endif

//=============================================================================
// Neural Quality Scorer (TensorRT Student Model)
//=============================================================================

namespace params {

class NeuralScorer {
public:
    NeuralScorer() = default;
    ~NeuralScorer();

    // Load TensorRT engine
    bool load(const std::string& enginePath);

    // Score batch of mel spectrograms
    // d_melSpecs: [batchSize, 1, 1001, 64] float
    // d_scores: [batchSize] float output (sigmoid 0-1)
    bool score(float* d_melSpecs, int batchSize, float* d_scores, cudaStream_t stream = 0);

    bool isReady() const { return ready_; }

private:
#ifdef ENABLE_NEURAL
    nvinfer1::IRuntime* runtime_ = nullptr;
    nvinfer1::ICudaEngine* engine_ = nullptr;
    nvinfer1::IExecutionContext* context_ = nullptr;
    std::string inputName_;
    std::string outputName_;
    int inputSize_ = 0;
    int batchDim_ = 0;  // Max batch from engine shape
#endif
    bool ready_ = false;
};

} // namespace params

#endif // NEURAL_SCORER_H
