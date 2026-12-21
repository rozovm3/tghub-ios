load("@rules_cc//cc:objc_library.bzl", "objc_library")
load("@rules_rust//rust:defs.bzl", "rust_library", "rust_static_library")

# TGHub: the TGHub Sync client core (https://github.com/rozovm3/tghub-sync-core, MIT, Rust), the part of TGHub Sync
# the iOS, Android and Desktop clients share. Built from source here, without MODULE.bazel: tghub/build.py pins
# MODULE.bazel and MODULE.bazel.lock to the official files, and a new crate repository would change both.
#
# - tghub-sync-core/: the core at commit 39822f34d6608a2a0c634a972b4a7c39953aee40 (`git archive` of Cargo.toml,
#   LICENSE, core/, ffi/). The app calls its C API, ffi/include/tghub_sync.h, through the TGHubSyncCore module.
# - Crates the app already builds come from the official crate repositories: sha2, hmac, ed25519-dalek, zeroize and
#   subtle from @wallet_engine_crates, libc from @mtproto_engine_crates (the same versions the core's Cargo.lock
#   resolves, or semver-compatible ones).
# - The rest, which nothing in the official app uses, are vendor/<crate>-<version>/: src/, Cargo.toml, licenses and
#   README (some crates include it as their documentation), copied unchanged from crates.io. Features and cfgs below
#   are what `cargo metadata --filter-platform aarch64-apple-ios` resolves for the core; generic-array's build script
#   only sets `relaxed_coherence` on rustc 1.41 and later, so the flag is given directly.
#
# Updating the core: replace tghub-sync-core/ with the new commit's `git archive`, and if its Cargo.lock changes a
# vendored crate, replace that crate here too.
#
# Flags as in third-party/tinylid/BUILD: pinned -Copt-level=3, NO -Clto (all Rust archives share one std),
# -Cpanic=abort on the archive.
_DEPENDENCY_FLAGS = [
    "--cap-lints=allow",
    "-Copt-level=3",
]

rust_library(
    name = "typenum",
    crate_name = "typenum",
    crate_root = "vendor/typenum-1.20.1/src/lib.rs",
    srcs = glob(["vendor/typenum-1.20.1/src/**/*.rs"]),
    compile_data = glob(["vendor/typenum-1.20.1/README.md"], allow_empty = True),
    edition = "2018",
    rustc_flags = _DEPENDENCY_FLAGS,
    version = "1.20.1",
)

rust_library(
    name = "generic_array",
    crate_name = "generic_array",
    crate_root = "vendor/generic-array-0.14.7/src/lib.rs",
    srcs = glob(["vendor/generic-array-0.14.7/src/**/*.rs"]),
    compile_data = glob(["vendor/generic-array-0.14.7/README.md"], allow_empty = True),
    crate_features = ["more_lengths"],
    edition = "2015",
    rustc_flags = _DEPENDENCY_FLAGS + ["--cfg", "relaxed_coherence"],
    version = "0.14.7",
    deps = [
        ":typenum",
    ],
)

rust_library(
    name = "crypto_common",
    crate_name = "crypto_common",
    crate_root = "vendor/crypto-common-0.1.7/src/lib.rs",
    srcs = glob(["vendor/crypto-common-0.1.7/src/**/*.rs"]),
    compile_data = glob(["vendor/crypto-common-0.1.7/README.md"], allow_empty = True),
    edition = "2018",
    rustc_flags = _DEPENDENCY_FLAGS,
    version = "0.1.7",
    deps = [
        ":generic_array",
        ":typenum",
    ],
)

rust_library(
    name = "inout",
    crate_name = "inout",
    crate_root = "vendor/inout-0.1.4/src/lib.rs",
    srcs = glob(["vendor/inout-0.1.4/src/**/*.rs"]),
    compile_data = glob(["vendor/inout-0.1.4/README.md"], allow_empty = True),
    edition = "2021",
    rustc_flags = _DEPENDENCY_FLAGS,
    version = "0.1.4",
    deps = [
        ":generic_array",
    ],
)

rust_library(
    name = "cipher",
    crate_name = "cipher",
    crate_root = "vendor/cipher-0.4.4/src/lib.rs",
    srcs = glob(["vendor/cipher-0.4.4/src/**/*.rs"]),
    compile_data = glob(["vendor/cipher-0.4.4/README.md"], allow_empty = True),
    crate_features = ["zeroize"],
    edition = "2021",
    rustc_flags = _DEPENDENCY_FLAGS,
    version = "0.4.4",
    deps = [
        ":crypto_common",
        ":inout",
        "@wallet_engine_crates//:zeroize",
    ],
)

rust_library(
    name = "aead",
    crate_name = "aead",
    crate_root = "vendor/aead-0.5.2/src/lib.rs",
    srcs = glob(["vendor/aead-0.5.2/src/**/*.rs"]),
    compile_data = glob(["vendor/aead-0.5.2/README.md"], allow_empty = True),
    crate_features = ["alloc"],
    edition = "2021",
    rustc_flags = _DEPENDENCY_FLAGS,
    version = "0.5.2",
    deps = [
        ":crypto_common",
        ":generic_array",
    ],
)

rust_library(
    name = "cfg_if",
    crate_name = "cfg_if",
    crate_root = "vendor/cfg-if-1.0.5/src/lib.rs",
    srcs = glob(["vendor/cfg-if-1.0.5/src/**/*.rs"]),
    compile_data = glob(["vendor/cfg-if-1.0.5/README.md"], allow_empty = True),
    edition = "2018",
    rustc_flags = _DEPENDENCY_FLAGS,
    version = "1.0.5",
)

rust_library(
    name = "cpufeatures",
    crate_name = "cpufeatures",
    crate_root = "vendor/cpufeatures-0.2.17/src/lib.rs",
    srcs = glob(["vendor/cpufeatures-0.2.17/src/**/*.rs"]),
    compile_data = glob(["vendor/cpufeatures-0.2.17/README.md"], allow_empty = True),
    edition = "2018",
    rustc_flags = _DEPENDENCY_FLAGS,
    version = "0.2.17",
    deps = [
        "@mtproto_engine_crates//:libc",
    ],
)

rust_library(
    name = "opaque_debug",
    crate_name = "opaque_debug",
    crate_root = "vendor/opaque-debug-0.3.1/src/lib.rs",
    srcs = glob(["vendor/opaque-debug-0.3.1/src/**/*.rs"]),
    compile_data = glob(["vendor/opaque-debug-0.3.1/README.md"], allow_empty = True),
    edition = "2018",
    rustc_flags = _DEPENDENCY_FLAGS,
    version = "0.3.1",
)

rust_library(
    name = "universal_hash",
    crate_name = "universal_hash",
    crate_root = "vendor/universal-hash-0.5.1/src/lib.rs",
    srcs = glob(["vendor/universal-hash-0.5.1/src/**/*.rs"]),
    compile_data = glob(["vendor/universal-hash-0.5.1/README.md"], allow_empty = True),
    edition = "2021",
    rustc_flags = _DEPENDENCY_FLAGS,
    version = "0.5.1",
    deps = [
        ":crypto_common",
        "@wallet_engine_crates//:subtle",
    ],
)

rust_library(
    name = "poly1305",
    crate_name = "poly1305",
    crate_root = "vendor/poly1305-0.8.0/src/lib.rs",
    srcs = glob(["vendor/poly1305-0.8.0/src/**/*.rs"]),
    compile_data = glob(["vendor/poly1305-0.8.0/README.md"], allow_empty = True),
    edition = "2021",
    rustc_flags = _DEPENDENCY_FLAGS,
    version = "0.8.0",
    deps = [
        ":cpufeatures",
        ":opaque_debug",
        ":universal_hash",
    ],
)

rust_library(
    name = "chacha20",
    crate_name = "chacha20",
    crate_root = "vendor/chacha20-0.9.1/src/lib.rs",
    srcs = glob(["vendor/chacha20-0.9.1/src/**/*.rs"]),
    compile_data = glob(["vendor/chacha20-0.9.1/README.md"], allow_empty = True),
    crate_features = ["zeroize"],
    edition = "2021",
    rustc_flags = _DEPENDENCY_FLAGS,
    version = "0.9.1",
    deps = [
        ":cfg_if",
        ":cipher",
        ":cpufeatures",
    ],
)

rust_library(
    name = "chacha20poly1305",
    crate_name = "chacha20poly1305",
    crate_root = "vendor/chacha20poly1305-0.10.1/src/lib.rs",
    srcs = glob(["vendor/chacha20poly1305-0.10.1/src/**/*.rs"]),
    compile_data = glob(["vendor/chacha20poly1305-0.10.1/README.md"], allow_empty = True),
    crate_features = ["alloc"],
    edition = "2021",
    rustc_flags = _DEPENDENCY_FLAGS,
    version = "0.10.1",
    deps = [
        ":aead",
        ":chacha20",
        ":cipher",
        ":poly1305",
        "@wallet_engine_crates//:zeroize",
    ],
)

rust_library(
    name = "hkdf",
    crate_name = "hkdf",
    crate_root = "vendor/hkdf-0.12.4/src/lib.rs",
    srcs = glob(["vendor/hkdf-0.12.4/src/**/*.rs"]),
    compile_data = glob(["vendor/hkdf-0.12.4/README.md"], allow_empty = True),
    edition = "2018",
    rustc_flags = _DEPENDENCY_FLAGS,
    version = "0.12.4",
    deps = [
        "@wallet_engine_crates//:hmac",
    ],
)

rust_library(
    name = "tghub_sync_core",
    crate_name = "tghub_sync_core",
    crate_root = "tghub-sync-core/core/src/lib.rs",
    srcs = glob(["tghub-sync-core/core/src/**/*.rs"]),
    edition = "2024",
    rustc_flags = [
        "-Copt-level=3",
        "-Ccodegen-units=1",
    ],
    version = "0.1.0",
    deps = [
        ":chacha20poly1305",
        ":hkdf",
        "@wallet_engine_crates//:ed25519-dalek",
        "@wallet_engine_crates//:sha2",
        "@wallet_engine_crates//:zeroize",
    ],
)

# The archive the app links: the core's C API (tgsync_*) and, through it, the core.
rust_static_library(
    name = "tghub_sync_archive",
    crate_name = "tghub_sync_ffi",
    crate_root = "tghub-sync-core/ffi/src/lib.rs",
    srcs = glob(["tghub-sync-core/ffi/src/**/*.rs"]),
    edition = "2024",
    rustc_flags = [
        "-Copt-level=3",
        "-Ccodegen-units=1",
        "-Cpanic=abort",
    ],
    version = "0.1.0",
    deps = [":tghub_sync_core"],
)

objc_library(
    name = "TGHubSyncCore",
    module_name = "TGHubSyncCore",
    enable_modules = True,
    hdrs = ["tghub-sync-core/ffi/include/tghub_sync.h"],
    includes = ["tghub-sync-core/ffi/include"],
    deps = [":tghub_sync_archive"],
    visibility = ["//visibility:public"],
)
