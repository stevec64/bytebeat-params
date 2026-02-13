#include "neural_scorer.h"
#include <cstdio>

#ifdef ENABLE_NEURAL
#include <fstream>
#include <iostream>
#include <vector>
#endif

namespace params {

NeuralScorer::~NeuralScorer() {
#ifdef ENABLE_NEURAL
    delete context_;
    delete engine_;
    delete runtime_;
#endif
}

bool NeuralScorer::load(const std::string& enginePath) {
#ifdef ENABLE_NEURAL
    // TensorRT logger
    struct Logger : public nvinfer1::ILogger {
        void log(Severity severity, const char* msg) noexcept override {
            if (severity <= Severity::kWARNING)
                std::cerr << "[TensorRT] " << msg << std::endl;
        }
    };
    static Logger logger;

    std::ifstream file(enginePath, std::ios::binary);
    if (!file.good()) {
        std::cerr << "Failed to open engine: " << enginePath << std::endl;
        return false;
    }

    file.seekg(0, std::ios::end);
    size_t size = file.tellg();
    file.seekg(0, std::ios::beg);

    std::vector<char> buffer(size);
    file.read(buffer.data(), size);
    file.close();

    runtime_ = nvinfer1::createInferRuntime(logger);
    if (!runtime_) return false;

    engine_ = runtime_->deserializeCudaEngine(buffer.data(), size);
    if (!engine_) return false;

    context_ = engine_->createExecutionContext();
    if (!context_) return false;

    // Get tensor names
    int numIO = engine_->getNbIOTensors();
    for (int i = 0; i < numIO; i++) {
        const char* name = engine_->getIOTensorName(i);
        auto mode = engine_->getTensorIOMode(name);
        if (mode == nvinfer1::TensorIOMode::kINPUT) {
            inputName_ = name;
            auto shape = engine_->getTensorShape(name);
            inputSize_ = 1;
            for (int j = 1; j < shape.nbDims; j++)
                if (shape.d[j] > 0) inputSize_ *= shape.d[j];
            batchDim_ = shape.d[0];
        } else {
            outputName_ = name;
        }
    }

    ready_ = true;
    printf("Neural scorer loaded: %s\n", enginePath.c_str());
    return true;
#else
    printf("Neural scoring disabled (ENABLE_NEURAL=OFF)\n");
    return false;
#endif
}

bool NeuralScorer::score(float* d_melSpecs, int batchSize, float* d_scores, cudaStream_t stream) {
#ifdef ENABLE_NEURAL
    if (!ready_) return false;

    const int MAX_BATCH = 256;
    const int MEL_SIZE = 1 * 1001 * 64;

    int processed = 0;
    while (processed < batchSize) {
        int subBatch = (batchSize - processed < MAX_BATCH) ? batchSize - processed : MAX_BATCH;

        nvinfer1::Dims inputDims;
        inputDims.nbDims = 4;
        inputDims.d[0] = subBatch;
        inputDims.d[1] = 1;
        inputDims.d[2] = 1001;
        inputDims.d[3] = 64;
        context_->setInputShape(inputName_.c_str(), inputDims);

        context_->setTensorAddress(inputName_.c_str(), d_melSpecs + processed * MEL_SIZE);
        context_->setTensorAddress(outputName_.c_str(), d_scores + processed);

        if (!context_->enqueueV3(stream)) {
            fprintf(stderr, "Neural inference failed at offset %d\n", processed);
            return false;
        }

        processed += subBatch;
    }

    return true;
#else
    return false;
#endif
}

} // namespace params
