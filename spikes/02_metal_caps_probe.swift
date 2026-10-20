#!/usr/bin/env swift
// Phase 0 Spike 2: Probe Metal 3 GPU capabilities relevant to Halo 3 rendering on this Mac.
import Metal
import Foundation

let devices = MTLCopyAllDevices()
if devices.isEmpty {
    fputs("FAIL: no Metal devices found\n", stderr)
    exit(1)
}

for dev in devices {
    print("=== \(dev.name) ===")
    print("  registryID:                     \(dev.registryID)")
    print("  isLowPower:                     \(dev.isLowPower)")
    print("  isRemovable:                    \(dev.isRemovable)")
    print("  hasUnifiedMemory:               \(dev.hasUnifiedMemory)")
    print("  supportsFamily(.mac2):          \(dev.supportsFamily(.mac2))")
    print("  supportsFamily(.metal3):        \(dev.supportsFamily(.metal3))")
    print("  argumentBuffersSupport:         Tier \(dev.argumentBuffersSupport.rawValue + 1) (raw=\(dev.argumentBuffersSupport.rawValue))")
    print("  readWriteTextureSupport:        Tier \(dev.readWriteTextureSupport.rawValue) (raw=\(dev.readWriteTextureSupport.rawValue))")
    print("  maxBufferLength:                \(dev.maxBufferLength) bytes (\(dev.maxBufferLength / (1024 * 1024)) MiB)")
    print("  recommendedMaxWorkingSetSize:   \(dev.recommendedMaxWorkingSetSize) bytes (\(dev.recommendedMaxWorkingSetSize / (1024 * 1024)) MiB)")
    print("  maxThreadsPerThreadgroup:       (\(dev.maxThreadsPerThreadgroup.width), \(dev.maxThreadsPerThreadgroup.height), \(dev.maxThreadsPerThreadgroup.depth))")
    print("  supportsBCTextureCompression:   \(dev.supportsBCTextureCompression)")
    print("  supports32BitFloatFiltering:    \(dev.supports32BitFloatFiltering)")
    print("  supports32BitMSAA:              \(dev.supports32BitMSAA)")
    print("  supportsQueryTextureLOD:        \(dev.supportsQueryTextureLOD)")
    print("  supportsShaderBarycentric:      \(dev.supportsShaderBarycentricCoordinates)")
    print("  supportsPullModelInterpolation: \(dev.supportsPullModelInterpolation)")
}
print("PASS: Metal 3 capability probe completed")
