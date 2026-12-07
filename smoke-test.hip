#include <hip/hip_runtime.h>

#include <cstdio>
#include <cstdlib>
#include <string_view>

static void check(hipError_t status, const char* operation)
{
    if (status != hipSuccess) {
        std::fprintf(stderr, "%s: %s\n", operation, hipGetErrorString(status));
        std::exit(EXIT_FAILURE);
    }
}

__global__ void write_result(int* result)
{
    *result = 42;
}

int main(int argc, char** argv)
{
    if (argc != 2) {
        return EXIT_FAILURE;
    }
    std::string_view target = argv[1];
    int device_count = 0;
    check(hipGetDeviceCount(&device_count), "hipGetDeviceCount");

    int device = 0;
    for (; device < device_count; ++device) {
        hipDeviceProp_t properties{};
        check(hipGetDeviceProperties(&properties, device), "hipGetDeviceProperties");
        std::string_view architecture = properties.gcnArchName;
        if (architecture.substr(0, architecture.find(':')) == target) {
            break;
        }
    }
    if (device == device_count) {
        std::fprintf(stderr, "HIP did not report a device matching %s\n", argv[1]);
        return EXIT_FAILURE;
    }
    check(hipSetDevice(device), "hipSetDevice");

    int* device_result = nullptr;
    check(hipMalloc(&device_result, sizeof(int)), "hipMalloc");
    write_result<<<1, 1>>>(device_result);
    check(hipGetLastError(), "kernel launch");

    int result = 0;
    check(hipMemcpy(&result, device_result, sizeof(result), hipMemcpyDeviceToHost), "hipMemcpy");
    check(hipFree(device_result), "hipFree");
    if (result != 42) {
        std::fprintf(stderr, "Expected 42 from the GPU, got %d\n", result);
        return EXIT_FAILURE;
    }
    std::printf("HIP kernel passed on %s.\n", argv[1]);
}
