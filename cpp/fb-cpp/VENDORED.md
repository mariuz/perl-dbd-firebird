# fb-cpp, vendored

A copy of [fb-cpp](https://github.com/asfernandes/fb-cpp) by Adriano dos
Santos Fernandes, under the MIT license (`LICENSE.md`), for DBD::FirebirdCpp.

- Commit: 340975e0aed6d34e0dcfb555f588e5e8aa1018bd (2026-10-06)
- What is here: `src/fb-cpp` as it is, without its `CMakeLists.txt`;
  `request/` and the services API (`BackupManager.cpp`,
  `DatabaseManager.cpp`, `ServiceManager.cpp`) are not compiled (the driver
  does not use them, and the services API needs the headers of Firebird 5.0)
- Added: `src/fb-cpp/fb-cpp-export.generated.h`, which CMake would generate
  (GenerateExportHeader); for a static build it exports everything

A compiler without `<format>` (GCC 12) gets `../compat/format`, which has only
what this commit uses of it: more does not compile.

To update: replace `src/fb-cpp` with the new commit's, keep the generated
header, change the commit above, and run the tests of DBD::FirebirdCpp.
