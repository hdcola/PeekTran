// Deliberately empty: this target only re-exports llama.cpp's C ABI header
// (include/shim.h) as a Swift-importable module. The implementation lives in
// the libllama.dylib that Scripts/setup_third_party.sh builds into
// third_party/llama.cpp (not committed), which PeekTranCore links against.
