"""NumPy implementation of the frozen SPENTY01 Entity inference protocol."""

import os
from pathlib import Path
import struct
import sys

# Each arena already runs multiple workers concurrently.
os.environ["OPENBLAS_NUM_THREADS"] = "1"

import numpy as np


TOKENS, FEATURES, WIDTH, HEADS = 31, 48, 256, 8
HEAD_WIDTH = WIDTH // HEADS
MAGIC = b"SPENTY01"


def linear(inputs, weights):
    matrix, bias = weights
    return inputs @ matrix.T + bias


def layer_norm(inputs, weights):
    scale, bias = weights
    centered = inputs - inputs.mean(axis=-1, keepdims=True)
    variance = np.mean(centered * centered, axis=-1, keepdims=True)
    return centered * (scale / np.sqrt(variance + 1e-5)) + bias


def gelu(inputs):
    # Abramowitz and Stegun 7.1.26 for the complementary error function.
    z = np.abs(inputs) * 0.7071067811865476
    t = 1 / (1 + 0.3275911 * z)
    poly = ((((1.061405429 * t - 1.453152027) * t + 1.421413741) * t
             - 0.284496736) * t + 0.254829592) * t
    tail = poly * np.exp(-z * z)
    return (0.5 * inputs) * np.where(inputs < 0, tail, 2 - tail)


class Entity:
    def __init__(self, file):
        raw = file.read_bytes()
        if not raw.startswith(MAGIC):
            raise ValueError("Expected a frozen SPENTY01 checkpoint")
        flat = np.frombuffer(raw, dtype="<f4", offset=len(MAGIC))
        offset = 0

        def take(*shape):
            nonlocal offset
            end = offset + int(np.prod(shape))
            if end > flat.size:
                raise ValueError("Incomplete SPENTY01 checkpoint")
            values = flat[offset:end].reshape(shape)
            offset = end
            return values

        def affine(inputs, outputs):
            return take(outputs, inputs), take(outputs)

        def norm():
            return take(WIDTH), take(WIDTH)

        self.identity = take(TOKENS, WIDTH)
        self.project = affine(FEATURES, WIDTH)
        self.layers = [(affine(WIDTH, 3 * WIDTH), affine(WIDTH, WIDTH),
                        affine(WIDTH, 4 * WIDTH), affine(4 * WIDTH, WIDTH), norm(), norm())
                       for _ in range(6)]
        self.norm = norm()
        self.policy = affine(WIDTH, 81)
        self.value = affine(WIDTH, 2)
        if offset != flat.size:
            raise ValueError("Unexpected trailing weights in SPENTY01 checkpoint")

    def predict(self, tokens):
        x = linear(tokens, self.project) + self.identity
        for qkv, project, expand, contract, attention_norm, feedforward_norm in self.layers:
            queries, keys, values = linear(layer_norm(x, attention_norm), qkv).reshape(
                len(x), TOKENS, 3, HEADS, HEAD_WIDTH).transpose(2, 0, 3, 1, 4)
            attention = (queries @ keys.swapaxes(-1, -2)) * (HEAD_WIDTH ** -0.5)
            attention -= attention.max(axis=-1, keepdims=True)
            np.exp(attention, out=attention)
            attention /= attention.sum(axis=-1, keepdims=True)
            heads = (attention @ values).transpose(0, 2, 1, 3).reshape(len(x), TOKENS, WIDTH)
            x += linear(heads, project)
            x += linear(gelu(linear(layer_norm(x, feedforward_norm), expand)), contract)
        cls = layer_norm(x[:, 0], self.norm)
        return np.concatenate((linear(cls, self.policy), np.tanh(linear(cls, self.value))), axis=-1)


def serve(path):
    model = Entity(path)
    source, output = sys.stdin.buffer, sys.stdout.buffer
    output.write(MAGIC)
    output.flush()
    while header := source.read(4):
        (size,) = struct.unpack("<I", header)
        if not 1 <= size <= 8:
            raise ValueError("Invalid inference batch size")
        payload = source.read(size * TOKENS * FEATURES * 4)
        tokens = np.frombuffer(payload, dtype="<f4").reshape(size, TOKENS, FEATURES)
        output.write(model.predict(tokens).astype("<f4", copy=False).tobytes())
        output.flush()


if __name__ == "__main__":
    serve(Path(sys.argv[1]))
