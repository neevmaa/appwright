# Native project compilation (fork development)

This new **Compile Native Project Folder** mode is separate from the original SwiftUI editor. It accepts an extracted folder with `NativeBuild.json`, compiles with the on-device Swift frontend against the installed iOS 27.3 SDK, links device objects and static/dynamic libraries, and writes `Payload/<name>.app` to an IPA. No guest launch, simulator, signing certificate, or remote service is required by this mode; the IPA still needs signing before installation.

## Current milestone and boundaries

- Explicit source paths, bridging header and include paths: no flattening or silently dropping files.
- Select only the `ios` arm64 device slice of dynamic `.xcframework` dependencies. Explicit static libraries and device object files.
- Link system frameworks (strong and weak), libraries, and `@executable_path/Frameworks`.
- Preserve Info.plist permissions and orientation while setting the manifest's identity/version.
- Preserve the directory tree of model, sample and resource files. Up to 512 MiB per file and 2 GiB total; streaming IPA ZIP output avoids loading all models into memory.
- Reject unsafe paths, symlinks, reserved destinations, overlapping resource paths and missing inputs. Do not execute project shell phases or run the built application.

**Not yet a complete Xcode replacement.** The upstream prebuilt Swift/LLVM library exposes its Swift frontend and Mach-O linker, not clang code generation. Supply compiled device arm64 `.o` files corresponding to each C-family implementation until a native clang frontend is integrated. Asset catalogs, storyboards, Metal shaders and other proprietary Xcode build tools must be supplied as compiled resources, not source catalogs. Package resolution, full `.pbxproj` interpretation, code-signing and automatic updates are deliberately outside this separate first mode. No iOS device compile has been verified yet.

## Midiverse feasibility

The independent [Midverse](https://github.com/neevmaa/Midverse) repository has two Objective-C implementations/bridging headers, an ONNXRuntime device XCFramework, a static native library, and several hundred MiB of AI/piano resources. Use only device-slice libraries and resource folders, excluding simulator components, old builds and history. The manifest generator will need a current source checkout, project Info.plist, all required downloaded model weights, and compiled icon assets and native objects. Nothing from the Midiverse repository is copied to this compiler repository.

Milestones remaining: in-process clang source compilation (requires extending/rebuilding ToolchainKit), support for precompiled `Assets.car`/alternate icon metadata from the same source assets, transactional import/export, and real iPhone/iPad build-and-install verification. Preserve all original Xcode build functionality; never redistribute Apple SDK files (download directly with the user's Apple account as upstream does). Retain the upstream AGPL-3.0 license and attributions.

For a basic smoke test, transfer `examples/NativeProject/` to Files on the iPhone or iPad, pick **Compile Native Project Folder** from the Projects `+` menu, select the folder, and tap Compile IPA. The `.github/workflows/build-device-compiler.yml` workflow is manually triggered for the one-time compiler app bootstrap and uses upstream's pinned Xcode 27.2 host toolchain; the compiler's downloadable guest SDK is 27.3. It never starts a simulator. The Linux workflow exercises the manifest, rejects unsafe paths, checks a 160 MiB resource and selects an arm64 device XCFramework slice.

## Experimental native-clang branch

This branch extends the in-process ToolchainKit entry points with Clang cc1 object emission, based on the pinned Swift 6.4.2 LLVM sources' public frontend API. The project build route now compiles `.m`, `.mm`, `.c`, `.cc` and `.cpp` into objects before Swift compile/link, without process spawning or JIT. It also accepts precompiled device objects instead. It is a **source-level implementation, not a verified device binary**. Rebuild ToolchainKit from source using `docs/building.md`, `scripts/build-ios.sh ios all all` and `scripts/package-toolchain.sh ios`; upstream prebuilt deps intentionally cannot be used with this modified shim. Then build the compiler's host IPA with the pinned host Xcode. The existing main branch retains compatibility with upstream prebuilt ToolchainKit and does not contain the new clang symbol. Before merging, verify on an actual device: Objective-C/C++ smoke tests, native Swift bridging, all Midiverse native asset and framework checks, and standalone IPA installation.

To prepare an actual Midiverse build folder locally, run `python3 scripts/native-build/prepare-midiverse.py <Midiverse checkout> <previous user-owned IPA> <previous IPA source commit> <new output folder>` after the existing project fetches its required precision model. The helper copies the current sources and models, keeps only the ONNXRuntime arm64 device slice, extracts the prior app's compiled icon resources only if the source catalog is unchanged, and writes the native-clang manifest. It does not modify or publish Midiverse, download any music, or extract an unrelated IPA. After a source-built native-clang compiler has been installed and verified, select the prepared folder from Files and export your own signed IPA using the normal signing flow.
