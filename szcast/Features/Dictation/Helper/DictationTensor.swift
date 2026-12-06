import Accelerate
import CoreML
import Foundation

enum DictationInferenceError: Error {
    case incompatibleModel, invalidAudio, outputLimit, parentExited
}

enum DictationTensor {
    static func zeros(_ shape: [Int], type: MLMultiArrayDataType = .float32) throws -> MLMultiArray {
        let array = try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: type)
        array.withUnsafeMutableBytes { bytes, _ in
            _ = bytes.initializeMemory(as: UInt8.self, repeating: 0)
        }
        return array
    }

    static func integer(_ value: Int, shape: [Int] = [1]) throws -> MLMultiArray {
        let array = try zeros(shape, type: .int32)
        setInteger(value, in: array)
        return array
    }

    /// Updates a pre-allocated `.int32` scalar/1-element tensor in place without heap allocations.
    static func setInteger(_ value: Int, in array: MLMultiArray) {
        if array.dataType == .int32 {
            array.withUnsafeMutableBufferPointer(ofType: Int32.self) { ptr, _ in
                if !ptr.isEmpty { ptr[0] = Int32(truncatingIfNeeded: value) }
            }
        } else if array.count > 0 {
            array[0] = NSNumber(value: value)
        }
    }

    static func predict(_ model: MLModel, _ inputs: [String: MLMultiArray]) throws -> MLFeatureProvider {
        try checkParent()
        return try model.prediction(from: MLDictionaryFeatureProvider(dictionary: inputs))
    }

    static func predict(_ model: MLModel, _ provider: MLFeatureProvider) throws -> MLFeatureProvider {
        try checkParent()
        return try model.prediction(from: provider)
    }

    static func array(_ name: String, from features: MLFeatureProvider) throws -> MLMultiArray {
        guard let array = features.featureValue(for: name)?.multiArrayValue else {
            throw DictationInferenceError.incompatibleModel
        }
        return array
    }

    static func indexOfMaximum(in scores: MLMultiArray) throws -> Int {
        guard scores.count > 0, scores.dataType == .float16,
            scores.shape.last?.intValue == scores.count, scores.strides.last?.intValue == 1
        else {
            throw DictationInferenceError.incompatibleModel
        }
        return try indexOfMaximumFloat16(in: scores)
    }

    static func indexOfMaximumFloat(in scores: MLMultiArray) throws -> Int {
        guard scores.count > 0,
            scores.shape.last?.intValue == scores.count, scores.strides.last?.intValue == 1
        else {
            throw DictationInferenceError.incompatibleModel
        }
        if scores.dataType == .float32 {
            var maxVal: Float = 0
            var maxIdx: vDSP_Length = 0
            scores.withUnsafeBufferPointer(ofType: Float.self) { buf in
                guard let base = buf.baseAddress else { return }
                vDSP_maxvi(base, 1, &maxVal, &maxIdx, vDSP_Length(scores.count))
            }
            return Int(maxIdx)
        }
        guard scores.dataType == .float16 else {
            throw DictationInferenceError.incompatibleModel
        }
        return try indexOfMaximumFloat16(in: scores)
    }

    private static func indexOfMaximumFloat16(in scores: MLMultiArray) throws -> Int {
        let values = try [Float](unsafeUninitializedCapacity: scores.count) { values, initialized in
            try scores.withUnsafeBytes { bytes in
                guard let srcBase = bytes.baseAddress,
                      let dstBase = values.baseAddress,
                      bytes.count >= scores.count * 2
                else {
                    throw DictationInferenceError.incompatibleModel
                }
                var source = vImage_Buffer(
                    data: UnsafeMutableRawPointer(mutating: srcBase),
                    height: 1, width: vImagePixelCount(scores.count), rowBytes: scores.count * 2)
                var destination = vImage_Buffer(
                    data: dstBase,
                    height: 1, width: vImagePixelCount(scores.count), rowBytes: scores.count * 4)
                let status = vImageConvert_Planar16FtoPlanarF(
                    &source, &destination, vImage_Flags(kvImageDoNotTile))
                guard status == kvImageNoError else {
                    throw DictationInferenceError.incompatibleModel
                }
            }
            initialized = scores.count
        }
        return Int(vDSP.indexOfMaximum(values).0)
    }

    static func load(_ name: String, at directory: URL, units: MLComputeUnits = .all) throws -> MLModel {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = units
        if units == .cpuAndGPU || units == .all {
            configuration.allowLowPrecisionAccumulationOnGPU = true
        }
        let compiledURL = directory.appendingPathComponent(
            name.hasSuffix(".mlmodelc") ? name : name + ".mlmodelc"
        )
        if FileManager.default.fileExists(atPath: compiledURL.path) {
            return try MLModel(contentsOf: compiledURL, configuration: configuration)
        }
        let packageName = name.hasSuffix(".mlpackage") ? name : name + ".mlpackage"
        let packageURL = directory.appendingPathComponent(packageName)
        guard FileManager.default.fileExists(atPath: packageURL.path) else {
            return try MLModel(contentsOf: compiledURL, configuration: configuration)
        }
        let tempCompiled = try MLModel.compileModel(at: packageURL)
        let cachedCompiled = packageURL.deletingPathExtension().appendingPathExtension("mlmodelc")
        if !FileManager.default.fileExists(atPath: cachedCompiled.path) {
            try? FileManager.default.moveItem(at: tempCompiled, to: cachedCompiled)
        }
        let loadURL = FileManager.default.fileExists(atPath: cachedCompiled.path) ? cachedCompiled : tempCompiled
        return try MLModel(contentsOf: loadURL, configuration: configuration)
    }

    static func isContiguous(_ array: MLMultiArray) -> Bool {
        let shape = array.shape.map(\.intValue)
        let strides = array.strides.map(\.intValue)
        guard !shape.isEmpty, shape.count == strides.count else { return false }
        var expectedStride = 1
        for idx in (0..<shape.count).reversed() {
            let dim = shape[idx]
            if dim > 1 && strides[idx] != expectedStride {
                return false
            }
            expectedStride *= max(1, dim)
        }
        return true
    }

    static func floatValues(from array: MLMultiArray) throws -> [Float] {
        guard array.count > 0 else { return [] }
        if isContiguous(array) {
            switch array.dataType {
            case .float32:
                var out = [Float](repeating: 0, count: array.count)
                var copied = false
                array.withUnsafeBufferPointer(ofType: Float.self) { buf in
                    guard buf.count >= array.count else { return }
                    for i in 0..<out.count { out[i] = buf[i] }
                    copied = true
                }
                if copied { return out }
            case .float16:
                return try [Float](unsafeUninitializedCapacity: array.count) { values, initialized in
                    try array.withUnsafeBytes { bytes in
                        guard let srcBase = bytes.baseAddress,
                              let dstBase = values.baseAddress,
                              bytes.count >= array.count * 2
                        else {
                            throw DictationInferenceError.incompatibleModel
                        }
                        var source = vImage_Buffer(
                            data: UnsafeMutableRawPointer(mutating: srcBase),
                            height: 1, width: vImagePixelCount(array.count), rowBytes: array.count * 2)
                        var destination = vImage_Buffer(
                            data: dstBase,
                            height: 1, width: vImagePixelCount(array.count), rowBytes: array.count * 4)
                        let status = vImageConvert_Planar16FtoPlanarF(
                            &source, &destination, vImage_Flags(kvImageDoNotTile))
                        guard status == kvImageNoError else {
                            throw DictationInferenceError.incompatibleModel
                        }
                    }
                    initialized = array.count
                }
            default:
                break
            }
        }
        if array.dataType == .float32 || array.dataType == .float16 {
            return MLShapedArray<Float>(converting: array).scalars
        }
        return (0..<array.count).map { array[$0].floatValue }
    }

    static func checkParent() throws {
        guard getppid() != 1 else { throw DictationInferenceError.parentExited }
    }
}
