load("@rules_cc//cc:objc_library.bzl", "objc_library")
load("@rules_rust//rust:defs.bzl", "rust_library", "rust_static_library")

# TGHub: the TGHub Sync client core (https://github.com/rozovm3/tghub-sync-core, MIT, Rust), the part of TGHub Sync
# the iOS, Android and Desktop clients share. Built from source here, without MODULE.bazel: tghub/build.py pins
# MODULE.bazel and MODULE.bazel.lock to the official files, and a new crate repository would change both.
#
# The core is commit ae4b3e4d4ae37ce22a95740051f590a56611da2f of that repository.
#
# - tghub-sync-core/: Cargo.toml, LICENSE, core/ and ffi/ of the core, unchanged but without the files of its tests
#   (`#[cfg(test)]`). The app calls its C API, ffi/include/tghub_sync.h, through the TGHubSyncCore module.
# - vendor/<crate>-<version>/: every crate of the core's Cargo.lock that aarch64-apple-ios needs, copied unchanged from
#   crates.io: the *.rs of src/ (no test data), Cargo.toml, licenses and README (some crates include it as their
#   documentation). The core's own
#   curve25519-dalek needs the feature `rand_core`, which the official @wallet_engine_crates build of it does not have;
#   and types of one build of a crate do not fit another, so all of them are here, in the versions the core is tested
#   with. Only libc (bindings, used by cpufeatures) comes from the official @mtproto_engine_crates.
# - Features and dependencies below are those of `cargo tree -e normal --target aarch64-apple-ios`. Two crates have a
#   build script, whose outcome is given directly: generic-array's sets `relaxed_coherence` on rustc 1.41 and later,
#   curve25519-dalek's chooses 64-bit arithmetic and, on everything but x86_64, the serial backend (its AVX-512 code,
#   RUSTSEC-2026-0620, is not compiled).
#
# Updating the core: replace tghub-sync-core/ with these files of the new version, and if its Cargo.lock changes a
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
    name = "zeroize",
    crate_name = "zeroize",
    crate_root = "vendor/zeroize-1.9.2/src/lib.rs",
    srcs = glob(["vendor/zeroize-1.9.2/src/**/*.rs"]),
    compile_data = glob(["vendor/zeroize-1.9.2/README.md"], allow_empty = True),
    crate_features = ["alloc"],
    edition = "2024",
    rustc_flags = _DEPENDENCY_FLAGS,
    version = "1.9.2",
)

rust_library(
    name = "generic_array",
    crate_name = "generic_array",
    crate_root = "vendor/generic-array-0.14.7/src/lib.rs",
    srcs = glob(["vendor/generic-array-0.14.7/src/**/*.rs"]),
    compile_data = glob(["vendor/generic-array-0.14.7/README.md"], allow_empty = True),
    crate_features = ["more_lengths", "zeroize"],
    edition = "2015",
    rustc_flags = _DEPENDENCY_FLAGS + [
        "--cfg",
        "relaxed_coherence",
    ],
    version = "0.14.7",
    deps = [
        ":typenum",
        ":zeroize",
    ],
)

rust_library(
    name = "rand_core",
    crate_name = "rand_core",
    crate_root = "vendor/rand_core-0.6.4/src/lib.rs",
    srcs = glob(["vendor/rand_core-0.6.4/src/**/*.rs"]),
    compile_data = glob(["vendor/rand_core-0.6.4/README.md"], allow_empty = True),
    edition = "2018",
    rustc_flags = _DEPENDENCY_FLAGS,
    version = "0.6.4",
)

rust_library(
    name = "crypto_common",
    crate_name = "crypto_common",
    crate_root = "vendor/crypto-common-0.1.7/src/lib.rs",
    srcs = glob(["vendor/crypto-common-0.1.7/src/**/*.rs"]),
    compile_data = glob(["vendor/crypto-common-0.1.7/README.md"], allow_empty = True),
    crate_features = ["rand_core"],
    edition = "2018",
    rustc_flags = _DEPENDENCY_FLAGS,
    version = "0.1.7",
    deps = [
        ":generic_array",
        ":rand_core",
        ":typenum",
    ],
)

rust_library(
    name = "aead",
    crate_name = "aead",
    crate_root = "vendor/aead-0.5.2/src/lib.rs",
    srcs = glob(["vendor/aead-0.5.2/src/**/*.rs"]),
    compile_data = glob(["vendor/aead-0.5.2/README.md"], allow_empty = True),
    crate_features = ["alloc", "rand_core", "stream"],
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
        ":zeroize",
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
    name = "subtle",
    crate_name = "subtle",
    crate_root = "vendor/subtle-2.6.1/src/lib.rs",
    srcs = glob(["vendor/subtle-2.6.1/src/**/*.rs"]),
    compile_data = glob(["vendor/subtle-2.6.1/README.md"], allow_empty = True),
    edition = "2018",
    rustc_flags = _DEPENDENCY_FLAGS,
    version = "2.6.1",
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
        ":subtle",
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
        ":opaque_debug",
        ":universal_hash",
    ],
)

rust_library(
    name = "chacha20poly1305",
    crate_name = "chacha20poly1305",
    crate_root = "vendor/chacha20poly1305-0.10.1/src/lib.rs",
    srcs = glob(["vendor/chacha20poly1305-0.10.1/src/**/*.rs"]),
    compile_data = glob(["vendor/chacha20poly1305-0.10.1/README.md"], allow_empty = True),
    crate_features = ["alloc", "stream"],
    edition = "2021",
    rustc_flags = _DEPENDENCY_FLAGS,
    version = "0.10.1",
    deps = [
        ":aead",
        ":chacha20",
        ":cipher",
        ":poly1305",
        ":zeroize",
    ],
)

rust_library(
    name = "block_buffer",
    crate_name = "block_buffer",
    crate_root = "vendor/block-buffer-0.10.4/src/lib.rs",
    srcs = glob(["vendor/block-buffer-0.10.4/src/**/*.rs"]),
    compile_data = glob(["vendor/block-buffer-0.10.4/README.md"], allow_empty = True),
    edition = "2018",
    rustc_flags = _DEPENDENCY_FLAGS,
    version = "0.10.4",
    deps = [
        ":generic_array",
    ],
)

rust_library(
    name = "digest",
    crate_name = "digest",
    crate_root = "vendor/digest-0.10.7/src/lib.rs",
    srcs = glob(["vendor/digest-0.10.7/src/**/*.rs"]),
    compile_data = glob(["vendor/digest-0.10.7/README.md"], allow_empty = True),
    crate_features = ["block-buffer", "core-api", "default", "mac", "subtle"],
    edition = "2018",
    rustc_flags = _DEPENDENCY_FLAGS,
    version = "0.10.7",
    deps = [
        ":block_buffer",
        ":crypto_common",
        ":subtle",
    ],
)

rust_library(
    name = "blake2",
    crate_name = "blake2",
    crate_root = "vendor/blake2-0.10.6/src/lib.rs",
    srcs = glob(["vendor/blake2-0.10.6/src/**/*.rs"]),
    compile_data = glob(["vendor/blake2-0.10.6/README.md"], allow_empty = True),
    edition = "2018",
    rustc_flags = _DEPENDENCY_FLAGS,
    version = "0.10.6",
    deps = [
        ":digest",
    ],
)

rust_library(
    name = "salsa20",
    crate_name = "salsa20",
    crate_root = "vendor/salsa20-0.10.2/src/lib.rs",
    srcs = glob(["vendor/salsa20-0.10.2/src/**/*.rs"]),
    compile_data = glob(["vendor/salsa20-0.10.2/README.md"], allow_empty = True),
    crate_features = ["zeroize"],
    edition = "2021",
    rustc_flags = _DEPENDENCY_FLAGS,
    version = "0.10.2",
    deps = [
        ":cipher",
    ],
)

rust_library(
    name = "crypto_secretbox",
    crate_name = "crypto_secretbox",
    crate_root = "vendor/crypto_secretbox-0.1.1/src/lib.rs",
    srcs = glob(["vendor/crypto_secretbox-0.1.1/src/**/*.rs"]),
    compile_data = glob(["vendor/crypto_secretbox-0.1.1/README.md"], allow_empty = True),
    crate_features = ["salsa20"],
    edition = "2021",
    rustc_flags = _DEPENDENCY_FLAGS,
    version = "0.1.1",
    deps = [
        ":aead",
        ":cipher",
        ":generic_array",
        ":poly1305",
        ":salsa20",
        ":subtle",
        ":zeroize",
    ],
)

rust_library(
    name = "curve25519_dalek",
    crate_name = "curve25519_dalek",
    crate_root = "vendor/curve25519-dalek-4.1.3/src/lib.rs",
    srcs = glob(["vendor/curve25519-dalek-4.1.3/src/**/*.rs"]),
    compile_data = glob(["vendor/curve25519-dalek-4.1.3/README.md"], allow_empty = True),
    crate_features = ["digest", "precomputed-tables", "rand_core", "zeroize"],
    edition = "2021",
    rustc_flags = _DEPENDENCY_FLAGS + [
        "--cfg",
        "curve25519_dalek_bits=\"64\"",
        "--cfg",
        "curve25519_dalek_backend=\"serial\"",
    ],
    version = "4.1.3",
    deps = [
        ":cfg_if",
        ":digest",
        ":rand_core",
        ":subtle",
        ":zeroize",
    ],
)

rust_library(
    name = "crypto_box",
    crate_name = "crypto_box",
    crate_root = "vendor/crypto_box-0.9.1/src/lib.rs",
    srcs = glob(["vendor/crypto_box-0.9.1/src/**/*.rs"]),
    compile_data = glob(["vendor/crypto_box-0.9.1/README.md"], allow_empty = True),
    crate_features = ["alloc", "rand_core", "salsa20", "seal"],
    edition = "2021",
    rustc_flags = _DEPENDENCY_FLAGS,
    version = "0.9.1",
    deps = [
        ":aead",
        ":blake2",
        ":crypto_secretbox",
        ":curve25519_dalek",
        ":salsa20",
        ":subtle",
        ":zeroize",
    ],
)

rust_library(
    name = "signature",
    crate_name = "signature",
    crate_root = "vendor/signature-2.2.0/src/lib.rs",
    srcs = glob(["vendor/signature-2.2.0/src/**/*.rs"]),
    compile_data = glob(["vendor/signature-2.2.0/README.md"], allow_empty = True),
    edition = "2021",
    rustc_flags = _DEPENDENCY_FLAGS,
    version = "2.2.0",
)

rust_library(
    name = "ed25519",
    crate_name = "ed25519",
    crate_root = "vendor/ed25519-2.2.3/src/lib.rs",
    srcs = glob(["vendor/ed25519-2.2.3/src/**/*.rs"]),
    compile_data = glob(["vendor/ed25519-2.2.3/README.md"], allow_empty = True),
    edition = "2021",
    rustc_flags = _DEPENDENCY_FLAGS,
    version = "2.2.3",
    deps = [
        ":signature",
    ],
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
    name = "sha2",
    crate_name = "sha2",
    crate_root = "vendor/sha2-0.10.9/src/lib.rs",
    srcs = glob(["vendor/sha2-0.10.9/src/**/*.rs"]),
    compile_data = glob(["vendor/sha2-0.10.9/README.md"], allow_empty = True),
    edition = "2018",
    rustc_flags = _DEPENDENCY_FLAGS,
    version = "0.10.9",
    deps = [
        ":cfg_if",
        ":cpufeatures",
        ":digest",
    ],
)

rust_library(
    name = "ed25519_dalek",
    crate_name = "ed25519_dalek",
    crate_root = "vendor/ed25519-dalek-2.2.0/src/lib.rs",
    srcs = glob(["vendor/ed25519-dalek-2.2.0/src/**/*.rs"]),
    compile_data = glob(["vendor/ed25519-dalek-2.2.0/README.md"], allow_empty = True),
    crate_features = ["fast", "zeroize"],
    edition = "2021",
    rustc_flags = _DEPENDENCY_FLAGS,
    version = "2.2.0",
    deps = [
        ":curve25519_dalek",
        ":ed25519",
        ":sha2",
        ":subtle",
        ":zeroize",
    ],
)

rust_library(
    name = "hmac",
    crate_name = "hmac",
    crate_root = "vendor/hmac-0.12.1/src/lib.rs",
    srcs = glob(["vendor/hmac-0.12.1/src/**/*.rs"]),
    compile_data = glob(["vendor/hmac-0.12.1/README.md"], allow_empty = True),
    edition = "2018",
    rustc_flags = _DEPENDENCY_FLAGS,
    version = "0.12.1",
    deps = [
        ":digest",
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
        ":hmac",
    ],
)

rust_library(
    name = "spake2",
    crate_name = "spake2",
    crate_root = "vendor/spake2-0.4.0/src/lib.rs",
    srcs = glob(["vendor/spake2-0.4.0/src/**/*.rs"]),
    compile_data = glob(["vendor/spake2-0.4.0/README.md"], allow_empty = True),
    edition = "2021",
    rustc_flags = _DEPENDENCY_FLAGS,
    version = "0.4.0",
    deps = [
        ":curve25519_dalek",
        ":hkdf",
        ":rand_core",
        ":sha2",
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
        ":crypto_box",
        ":ed25519_dalek",
        ":hkdf",
        ":rand_core",
        ":sha2",
        ":spake2",
        ":subtle",
        ":zeroize",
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
    deps = [
        ":tghub_sync_core",
        ":zeroize",
    ],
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
