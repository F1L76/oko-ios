#import "OnnxRuntimeBindings.h"
#include <onnxruntime/onnxruntime_cxx_api.h>
#include <array>
#include <memory>
#include <stdexcept>

@interface OkoTensor ()
@property(nonatomic, readwrite, copy) NSData *values;
@property(nonatomic, readwrite, copy) NSArray<NSNumber *> *shape;
@end
@implementation OkoTensor
@end

static void report(NSError **out, const std::exception &e) {
    if (out) {
        NSString *message = [NSString stringWithUTF8String:e.what()] ?: @"ONNX Runtime error";
        *out = [NSError errorWithDomain:@"ru.oko.onnx" code:1 userInfo:@{NSLocalizedDescriptionKey: message}];
    }
}

@implementation OkoModel {
    std::unique_ptr<Ort::Session> _session;
    std::string _input, _output;
}
- (instancetype)initWithPath:(NSString *)path error:(NSError **)error {
    self = [super init];
    if (!self) return nil;
    try {
        static Ort::Env env(ORT_LOGGING_LEVEL_WARNING, "OKO");
        Ort::SessionOptions options;
        options.SetIntraOpNumThreads(4);
        options.AddConfigEntry("session.intra_op.allow_spinning", "0");
        _session = std::make_unique<Ort::Session>(env, path.fileSystemRepresentation, options);
        if (_session->GetInputCount() != 1 || _session->GetOutputCount() < 1)
            throw std::runtime_error("Expected a single input and at least one output");
        Ort::AllocatorWithDefaultOptions alloc;
        _input = _session->GetInputNameAllocated(0, alloc).get();
        _output = _session->GetOutputNameAllocated(0, alloc).get();
        auto info = _session->GetInputTypeInfo(0);
        auto tensor = info.GetTensorTypeAndShapeInfo();
        auto shape = tensor.GetShape();
        if (shape.size() != 4 || shape[0] != 1 || shape[1] != 3 || shape[2] != shape[3] ||
            shape[2] <= 0 || shape[2] > 4096 || tensor.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT)
            throw std::runtime_error("Expected float32 input [1,3,S,S] with a fixed image size");
        _side = (NSInteger)shape[2];
        return self;
    } catch (const std::exception &e) {
        report(error, e);
        return nil;
    }
}

- (OkoTensor *)run:(NSData *)input error:(NSError **)error {
    try {
        const size_t count = 3 * (size_t)_side * _side;
        if (input.length != count * sizeof(float))
            throw std::runtime_error("Input element count does not match ONNX model");
        const std::array<int64_t, 4> shape = {1, 3, _side, _side};
        auto memory = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
        // ORT borrows the input buffer only during synchronous Run.
        auto value = Ort::Value::CreateTensor<float>(memory, (float *)input.bytes, count, shape.data(), shape.size());
        const char *inName = _input.c_str(), *outName = _output.c_str();
        auto results = _session->Run(Ort::RunOptions{nullptr}, &inName, &value, 1, &outName, 1);
        auto &output = results.at(0);
        auto info = output.GetTensorTypeAndShapeInfo();
        if (info.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT)
            throw std::runtime_error("Expected float32 output");
        NSMutableArray<NSNumber *> *dims = [NSMutableArray array];
        for (auto d : info.GetShape()) [dims addObject:@(d)];
        OkoTensor *result = [[OkoTensor alloc] init];
        result.shape = dims;
        result.values = [NSData dataWithBytes:output.GetTensorData<float>() length:info.GetElementCount() * sizeof(float)];
        return result;
    } catch (const std::exception &e) {
        report(error, e);
        return nil;
    }
}
@end
