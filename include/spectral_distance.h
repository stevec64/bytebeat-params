#ifndef SPECTRAL_DISTANCE_H
#define SPECTRAL_DISTANCE_H

#include <cuda_runtime.h>
#include <cufft.h>
#include <cstdint>

//=============================================================================
// Mel Spectrogram + Spectral Distance
//=============================================================================

namespace params {

// Mel spectrogram constants (matches bytebeat-gpu/nn for neural compatibility)
constexpr int MEL_TIME_FRAMES = 1001;
constexpr int MEL_BINS = 64;
constexpr int FFT_SIZE = 512;
constexpr int HOP_SIZE = 256;
constexpr int MEL_FLOATS_PER_SAMPLE = MEL_TIME_FRAMES * MEL_BINS;  // 64,064

// Initialize mel spectrogram context (filterbank, FFT plans, buffers)
void mel_init(int maxBatchSize, int audioLength);

// Free mel spectrogram context
void mel_free();

// Compute mel spectrograms from audio
// d_audio: [batchSize, audioLength] uint8
// d_melSpec: [batchSize, 1, 1001, 64] float (pre-allocated)
void audio_to_mel(const uint8_t* d_audio, float* d_melSpec,
                  int batchSize, int audioLength, cudaStream_t stream = 0);

// Compute L2 distance between two mel spectrograms on device
// d_melA, d_melB: [1, MEL_TIME_FRAMES, MEL_BINS] float
// Returns scalar L2 distance
float mel_l2_distance(const float* d_melA, const float* d_melB, cudaStream_t stream = 0);

// Batch L2 distances: distance between consecutive mel specs
// d_mels: [count, MEL_TIME_FRAMES, MEL_BINS]
// d_distances: [count-1] output
void mel_adjacent_distances(const float* d_mels, float* d_distances,
                            int count, cudaStream_t stream = 0);

} // namespace params

#endif // SPECTRAL_DISTANCE_H
