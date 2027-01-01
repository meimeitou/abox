import 'dart:ffi';

const expectedAbiVersion = 5;
const libraryPath = String.fromEnvironment('ABOX_LIB');

int readAbiVersion(String path) {
  final library = DynamicLibrary.open(path);
  final version = library.lookupFunction<Uint32 Function(), int Function()>(
    'abox_abi_version',
  );
  return version();
}
