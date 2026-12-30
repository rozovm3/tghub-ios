#!/usr/bin/env python3
"""TGHub iOS build driver for GitHub Actions (macOS arm64 runner).

Builds one of two sources:
  clean  the official Telegram-iOS commit pinned in pins.json, from TelegramMessenger
  tghub  this fork's commit (GITHUB_SHA), which must sit on top of that pinned commit

Steps, each a separate workflow step so the log shows where a run failed:

  prepare  toolchain check, the source and its 14 gitlinks, build configuration
  build    bazel build of //Telegram:Telegram for arm64 devices
  package  ad-hoc signature with the App Group entitlement, IPA checks

With TGHUB_CONFIG=selftest instead: prepare, then

  selftest  TGHub's own checks (//submodules/TelegramCore:TGHubSyncTests) in an iOS simulator, debug. No app is built,
            and no secret is read: the configuration gets a placeholder in place of api_id/api_hash, with which
            "build" and "package" refuse to run.

Inputs come from the environment (see ENV below). Secrets (TG_API_ID, TG_API_HASH)
are written only to a 0600 file under the work directory and never printed.

The bazel command line mirrors upstream build-system/Make/Make.py at the pinned
commit (configurations debug_arm64 / release_arm64) plus the flags a device build
without provisioning profiles needs. Re-check it whenever the upstream pin moves.
"""

import hashlib
import json
import os
import platform
import re
import shutil
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
PINS = json.loads((HERE / "pins.json").read_text())
TARGET = "//Telegram:Telegram"
SELFTEST_TARGET = "//submodules/TelegramCore:TGHubSyncTests"
IPA_NAME = "TGHub.ipa"
# Not Telegram's: what the self-test's configuration holds, never an app's.
PLACEHOLDER_API_ID = "1"
PLACEHOLDER_API_HASH = "0" * 32

# ENV: variables this script reads.
#   TGHUB_WORK        work directory (created by the workflow, beside the checkout)
#   TGHUB_VARIANT     "clean" or "tghub"
#   GITHUB_SERVER_URL, GITHUB_REPOSITORY, GITHUB_SHA  this fork and commit (set by Actions)
#   TGHUB_CONFIG      "debug" or "release"; "selftest" for the self-test alone
#   TGHUB_BUNDLE_ID   base bundle id; AltStore appends the team id when it re-signs
#   TGHUB_BUILD_NUMBER  CFBundleVersion (integer)
#   TGHUB_DISK_CACHE  bazel --disk_cache directory (may be empty)
#   TGHUB_REPO_CACHE  bazel --repository_cache directory
#   TG_API_ID, TG_API_HASH  secrets, needed by "prepare" only, and not for the self-test


def require(condition, message):
    if not condition:
        raise SystemExit(f"TGHub build stopped: {message}")


def env(name):
    value = os.environ.get(name, "")
    require(value, f"missing environment variable {name}")
    return value


def sha256(path):
    digest = hashlib.sha256()
    with Path(path).open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def run(argv, **kwargs):
    print("+ " + " ".join(str(a) for a in argv), flush=True)
    subprocess.run([str(a) for a in argv], check=True, **kwargs)


def capture(argv, **kwargs):
    return subprocess.check_output([str(a) for a in argv], text=True, **kwargs).strip()


def git(repo, *args):
    return capture(["git", "-C", repo, *args])


def summary(text):
    path = os.environ.get("GITHUB_STEP_SUMMARY")
    if path:
        with open(path, "a", encoding="utf-8") as stream:
            stream.write(text + "\n")
    print(text, flush=True)


def work():
    root = Path(env("TGHUB_WORK")).resolve()
    root.mkdir(parents=True, exist_ok=True)
    return root


def variant():
    value = env("TGHUB_VARIANT")
    require(value in ("clean", "tghub"), "TGHUB_VARIANT must be clean or tghub")
    return value


def configuration():
    value = env("TGHUB_CONFIG")
    require(value in ("debug", "release"), "TGHUB_CONFIG must be debug or release")
    return value


def is_selftest():
    return env("TGHUB_CONFIG") == "selftest"


# ---------------------------------------------------------------- prepare

METAL_PROBE = ["/usr/bin/xcrun", "--sdk", "iphoneos", "metal", "--version"]


def metal_available(wait=0):
    # The downloaded toolchain is mounted after xcodebuild returns, so give it time; xcrun's
    # lookup cache is cleared so a "missing" answer from before the download is not reused.
    for attempt in range(wait // 10 + 1):
        if attempt:
            time.sleep(10)
        subprocess.run(["/usr/bin/xcrun", "--kill-cache"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if subprocess.run(METAL_PROBE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0:
            return True
    return False


def metal_toolchain():
    # Since Xcode 26 the Metal compiler is a separate component of Apple's, and some Codemagic
    # hosts of the same Xcode 27.1 image have it while others do not; the app's .metal shaders
    # need it. Download it; if it does not mount (a known permission problem), retry as root.
    if metal_available():
        return
    for how, prefix in (("", []), (" as root", ["/usr/bin/sudo", "-n"])):
        argv = [*prefix, "/usr/bin/xcodebuild", "-downloadComponent", "MetalToolchain"]
        print("+ " + " ".join(argv), flush=True)
        subprocess.run(argv)  # its outcome is what the probe sees, not its exit status
        if metal_available(wait=60):
            summary(f"- Metal Toolchain downloaded{how} (xcodebuild -downloadComponent MetalToolchain)")
            return
    for argv in (["/usr/bin/xcodebuild", "-showComponent", "MetalToolchain"], METAL_PROBE):
        print("+ " + " ".join(argv), flush=True)
        subprocess.run(argv)
    require(False, "Metal Toolchain still missing after xcodebuild -downloadComponent")


def toolchain(root):
    require(platform.system() == "Darwin" and platform.machine() == "arm64", "needs a macOS arm64 runner")
    xcode = capture(["/usr/bin/xcodebuild", "-version"]).splitlines()
    require(xcode[:2] == [f'Xcode {PINS["xcode_version"]}', f'Build version {PINS["xcode_build"]}'],
            f"unexpected Xcode: {xcode}")
    sdk = capture(["/usr/bin/xcrun", "--sdk", "iphoneos", "--show-sdk-version"])
    require(sdk == PINS["xcode_version"], f"unexpected iphoneos SDK {sdk}")
    metal_toolchain()
    bazel = root / "bazel"
    if not bazel.is_file() or sha256(bazel) != PINS["bazel_sha256"]:
        version = PINS["bazel_version"]
        run(["/usr/bin/curl", "--fail", "--silent", "--show-error", "--location", "--proto", "=https",
             "--max-time", "300", "--output", bazel,
             f"https://releases.bazel.build/{version}/release/bazel-{version}-darwin-arm64"])
    require(sha256(bazel) == PINS["bazel_sha256"], "bazel binary digest mismatch")
    bazel.chmod(0o755)
    summary(f"- Xcode {PINS['xcode_version']} ({PINS['xcode_build']}), iphoneos SDK {sdk}, "
            f"bazel {PINS['bazel_version']}, {os.cpu_count()} CPU")


def fetch_pinned(repo, url, object_id):
    require(url.startswith("https://github.com/"), f"non-GitHub source {url}")
    repo.mkdir(parents=True, exist_ok=True)
    run(["git", "init", "-q", repo])
    run(["git", "-C", repo, "config", "core.autocrlf", "false"])
    # Maintenance started by one fetch goes on in the background and rewrites .git/shallow
    # under the next one ("shallow file has changed since we read it").
    run(["git", "-C", repo, "config", "maintenance.auto", "false"])
    run(["git", "-C", repo, "config", "gc.auto", "0"])
    run(["git", "-C", repo, "remote", "add", "origin", url])
    run(["git", "-C", repo, "-c", "fetch.fsckObjects=true", "fetch", "--quiet", "--depth=1",
         "--no-tags", "--no-recurse-submodules", "origin", object_id])
    require(git(repo, "rev-parse", "FETCH_HEAD") == object_id, f"wrong object fetched for {url}")


def gitlinks(repo, tree):
    links = {}
    for row in git(repo, "ls-tree", "-r", tree).splitlines():
        meta, path = row.split("\t", 1)
        mode, kind, commit = meta.split()
        if mode == "160000":
            links[path] = commit
    return links


def source(root, variant):
    repo = root / "Telegram-iOS"
    if repo.exists():
        shutil.rmtree(repo)
    base = PINS["telegram_commit"]
    tag = "refs/tags/" + PINS["telegram_tag"]
    live = capture(["git", "ls-remote", "--exit-code", "--refs", PINS["telegram_url"], tag])
    require(live == f'{PINS["telegram_tag_object"]}\t{tag}', "upstream release tag moved")
    if variant == "clean":
        fetch_pinned(repo, PINS["telegram_url"], PINS["telegram_tag_object"])
        require(git(repo, "rev-parse", "FETCH_HEAD^{commit}") == base, "release tag points to another commit")
        commit = base
    else:
        url = f'{env("GITHUB_SERVER_URL")}/{env("GITHUB_REPOSITORY")}'
        commit = env("GITHUB_SHA")
        require(re.fullmatch(r"[0-9a-f]{40}", commit), "bad GITHUB_SHA")
        fetch_pinned(repo, url, commit)
        # Our commits must sit on top of the pinned official commit: deepen until it is reached.
        depth = 64
        while base not in git(repo, "rev-list", "FETCH_HEAD").split():
            require(depth < 2000, f"{commit} is not based on the pinned upstream commit {base}")
            depth *= 4
            run(["git", "-C", repo, "fetch", "--quiet", f"--depth={depth}", "--no-tags", "origin", commit])
        ours = git(repo, "log", "--reverse", "--format=%h %s", f"{base}..{commit}").splitlines()
        summary(f"- TGHub `{commit[:12]}`: {len(ours)} commits on top of the official commit")
        for line in ours:
            short, _, subject = line.partition(" ")
            summary(f"  - `{short}` {subject}")
    run(["git", "-C", repo, "-c", "advice.detachedHead=false", "checkout", "--quiet", "--detach", commit])
    expected = {path: entry["commit"] for path, entry in PINS["gitlinks"].items()}
    require(gitlinks(repo, commit) == expected, "gitlinks differ from pins.json")

    def acquire(item):
        path, entry = item
        sub = repo / path
        fetch_pinned(sub, entry["url"], entry["commit"])
        run(["git", "-C", sub, "-c", "advice.detachedHead=false", "checkout", "--quiet", "--detach", entry["commit"]])
        require(not gitlinks(sub, "HEAD"), f"unexpected nested gitlink in {path}")

    with ThreadPoolExecutor(max_workers=4) as pool:
        list(pool.map(acquire, PINS["gitlinks"].items()))
    # Our commits must not touch the pinned dependency inputs (MODULE.bazel.lock and the like).
    verify_dependency_inputs(repo)
    require(not git(repo, "status", "--porcelain", "--untracked-files=all"), "checkout is not clean")
    summary(f"- Official base: Telegram-iOS `{PINS['telegram_tag']}` = `{base}`, {len(expected)} gitlinks verified")
    return repo


def verify_dependency_inputs(repo):
    observed = {path: sha256(repo / path) for path in PINS["file_sha256"]}
    require(observed == PINS["file_sha256"], "dependency input SHA-256 mismatch (MODULE.bazel.lock etc.)")
    versions = json.loads((repo / "versions.json").read_text())
    require(versions["app"] == "13.5" and versions["xcode"] == PINS["xcode_version"] and
            versions["bazel"] == f'{PINS["bazel_version"]}:{PINS["bazel_sha256"]}',
            "versions.json disagrees with pins.json")


def write_configuration(root):
    if is_selftest():
        api_id, api_hash = PLACEHOLDER_API_ID, PLACEHOLDER_API_HASH
    else:
        configuration()
        api_id = env("TG_API_ID").strip()
        api_hash = env("TG_API_HASH").strip()
        require(api_hash != PLACEHOLDER_API_HASH, "an app needs a real TG_API_HASH")
    require(re.fullmatch(r"[1-9][0-9]{0,11}", api_id), "TG_API_ID must be a positive integer")
    require(re.fullmatch(r"[0-9a-f]{32}", api_hash), "TG_API_HASH must be 32 lowercase hex digits")
    bundle_id = env("TGHUB_BUNDLE_ID")
    require(re.fullmatch(r"[A-Za-z][A-Za-z0-9-]*(\.[A-Za-z0-9-]+)+", bundle_id), "bad TGHUB_BUNDLE_ID")
    path = root / "configuration.json"
    old_umask = os.umask(0o077)
    try:
        path.write_text(json.dumps({
            "bundle_id": bundle_id,
            "api_id": api_id,
            "api_hash": api_hash,
            "team_id": "0000000000",
            # false: an internal build checks a remote URL for updates (AppDelegate) and
            # prompts to send crash reports. Neither is wanted.
            "is_internal_build": "false",
            "is_appstore_build": "false",
            "appstore_id": "0",
            "app_specific_url_scheme": "tghub",
            "premium_iap_product_id": "",
            "enable_siri": False,
            "enable_icloud": False,
        }), encoding="utf-8")
    finally:
        os.umask(old_umask)
    return path


def configure(root, repo):
    config = write_configuration(root)
    # Same generator and checks Make.py runs before a build. Xcode-managed codesigning
    # without provisioning profiles: nothing is fetched and no certificate is needed.
    run([sys.executable, "-B", "-c", """
import sys
from pathlib import Path
from types import SimpleNamespace
sys.path.insert(0, str(Path.cwd() / "build-system/Make"))
import Make
for check in (Make.PostboxImportCheck, Make.QuickJSImportCheck):
    if check.run(str(Path.cwd())) != 0:
        raise SystemExit(1)
Make.resolve_configuration(str(Path.cwd()), SimpleNamespace(bazel=sys.argv[1]),
    SimpleNamespace(configurationPath=sys.argv[2], gitCodesigningRepository=None,
                    codesigningInformationPath=None, xcodeManagedCodesigning=True), None)
""", root / "bazel", config], cwd=repo)
    generated = repo / "build-input" / "configuration-repository"
    require(not list(generated.rglob("*.mobileprovision")), "unexpected provisioning profile")
    variables = (generated / "variables.bzl").read_text()
    require('telegram_aps_environment = ""' in variables, "unexpected push entitlement")
    config.unlink()


# rules_apple (the pinned ali-fareed fork) fails every device build without a provisioning
# profile: its provisioning partial calls fail() when the attribute is unset. Upstream always
# builds devices with a profile. With no profile there is nothing to embed, so the partial
# returns an empty result instead; AltStore embeds its own profile when it re-signs the app.
RULES_APPLE_PROFILE_PARTIAL = "build-system/bazel-rules/rules_apple/apple/internal/partials/provisioning_profile.bzl"
RULES_APPLE_PROFILE_PARTIAL_SHA256 = "55ae9ac7428b10967ef3bcf5c4d6e9f571ef40fe2cd0d4ee4e9a993dab182c3f"
RULES_APPLE_PROFILE_FAIL = """    if not profile_artifact:
        fail(
            "\\n".join([
                "ERROR: In {}:".format(str(rule_label)),
                "Building for device, but no provisioning_profile attribute was set.",
            ]),
        )
"""
RULES_APPLE_PROFILE_SKIP = """    if not profile_artifact:
        # TGHub: an unsigned device build for AltStore embeds no profile.
        return struct()
"""


def allow_device_build_without_profile(repo):
    path = repo / RULES_APPLE_PROFILE_PARTIAL
    require(sha256(path) == RULES_APPLE_PROFILE_PARTIAL_SHA256, "rules_apple provisioning partial changed")
    text = path.read_text()
    require(text.count(RULES_APPLE_PROFILE_FAIL) == 1, "rules_apple provisioning check not found")
    path.write_text(text.replace(RULES_APPLE_PROFILE_FAIL, RULES_APPLE_PROFILE_SKIP))
    summary("- rules_apple: device build without a provisioning profile allowed (no profile embedded)")


TD_BUILD_SCRIPT = "third-party/td/build-td-bazel.sh"
TD_BUILD_SCRIPT_SHA256 = "8e4e66dc7c64680fe6a20c61c61dc75bb56e24f78ed465edb82244d17363b58f"
TD_CMAKE_EDITS = (
    ('cmake -DTD_GENERATE_SOURCE_FILES=ON ../td\n',
     'cmake -DCCACHE_FOUND=OFF -DTD_GENERATE_SOURCE_FILES=ON ../td\n'),
    ('options="$options -DIOS_DEPLOYMENT_TARGET=13.0"\n',
     'options="$options -DIOS_DEPLOYMENT_TARGET=13.0"\noptions="$options -DCCACHE_FOUND=OFF"\n'),
)


def build_td_without_ccache(repo):
    # tdlib's CMake looks for ccache outside PATH too (Homebrew on Codemagic's image) and then
    # calls it by bare name, which bazel's genrule PATH (/bin:/usr/bin:/usr/local/bin) cannot run.
    path = repo / TD_BUILD_SCRIPT
    require(sha256(path) == TD_BUILD_SCRIPT_SHA256, "td build script changed")
    text = path.read_text()
    for old, new in TD_CMAKE_EDITS:
        require(text.count(old) == 1, f"td build script line not found: {old.strip()}")
        text = text.replace(old, new)
    path.write_text(text)
    summary("- tdlib: built without ccache (CCACHE_FOUND=OFF)")


def prepare():
    root = work()
    toolchain(root)
    if is_selftest():
        simulator()
    repo = source(root, variant())
    allow_device_build_without_profile(repo)
    build_td_without_ccache(repo)
    configure(root, repo)


# ---------------------------------------------------------------- build

def bazel_arguments(root, repo, selftest=False):
    cpus = os.cpu_count() or 4
    disk_cache = os.environ.get("TGHUB_DISK_CACHE", "")
    args = [
        root / "bazel",
        "--nosystem_rc", "--nohome_rc",
        f"--output_user_root={root / 'bazel-root'}",
        *(["test", SELFTEST_TARGET] if selftest else ["build", TARGET]),
        "--lockfile_mode=error",
        "--announce_rc", "--keep_going", "--verbose_failures", "--color=no", "--curses=no", "--show_timestamps",
        "--show_progress_rate_limit=30",
        # Make.py common_args
        "--features=swift.use_global_module_cache",
        f"--repository_cache={env('TGHUB_REPO_CACHE')}",
        f"--disk_cache={disk_cache}",
        "--remote_cache=", "--remote_executor=",
        f"--define=buildNumber={env('TGHUB_BUILD_NUMBER')}",
        "--//Telegram:disableExtensions",
        "--//Telegram:disableProvisioningProfiles",
        "--//Telegram:embedWatchApp=false",
        # Device build without a profile (rules_apple patched in prepare, see above);
        # the app is signed ad hoc in "package" and re-signed by AltStore on Windows.
        *([] if selftest else ["--features=disable_legacy_signing"]),
        f'--xcode_version={PINS["xcode_version"]}',
        f"--ios_multi_cpus={'sim_arm64' if selftest else 'arm64'}",
        "--watchos_cpus=arm64_32",
        "--apple_generate_dsym=false",
        # JSCImportCheck.SWITCH_DEFINE: Make.py sets it for debug_arm64 and release_arm64.
        "--define=wr_engine_jsc=1",
        f"--build_event_json_file={root / 'build-events.json'}",
    ]
    if selftest or configuration() == "debug":
        args += ["-c", "dbg",
                 "--@build_bazel_rules_swift//swift:copt=-j",
                 f"--@build_bazel_rules_swift//swift:copt={max(cpus - 2, 2)}"]
    else:
        args += ["-c", "opt",
                 "--@rules_rust//rust/settings:lto=fat",
                 "--features=swift.opt_uses_wmo",
                 "--features=swift.opt_uses_osize",
                 "--features=dead_strip",
                 "--objc_enable_binary_stripping"]
    return args


def prepared_variables(repo):
    path = repo / "build-input" / "configuration-repository" / "variables.bzl"
    require(path.is_file(), "run prepare first")
    return path.read_text()


def build():
    configuration()
    root = work()
    repo = root / "Telegram-iOS"
    require(PLACEHOLDER_API_HASH not in prepared_variables(repo), "prepared for the self-test, not for an app")
    arguments = bazel_arguments(root, repo)
    try:
        run(arguments, cwd=repo)
    except subprocess.CalledProcessError:
        # Now and then a step of Telegram's tools fails by chance. What is built stays; a real error fails again.
        summary("- The build failed once; what was missing is built again.")
        run(arguments, cwd=repo)


# ---------------------------------------------------------------- selftest

def simulator():
    """The newest iOS this Mac has a simulator for, and an iPhone it runs: (device type, version). The runner images
    differ in both, so nothing is pinned; the test's runner makes a simulator of its own from them."""
    listed = json.loads(capture(["/usr/bin/xcrun", "simctl", "list", "--json", "runtimes"]))["runtimes"]
    found = []
    for runtime in listed:
        name = re.fullmatch(r"iOS (\d+(?:\.\d+)*)", runtime.get("name", ""))
        phones = [device["name"] for device in runtime.get("supportedDeviceTypes", [])
                  if device.get("productFamily", "iPhone") == "iPhone" and device["name"].startswith("iPhone")]
        if name and runtime.get("isAvailable") and phones:
            found.append(([int(part) for part in name[1].split(".")], name[1], phones))
    require(found, "this Mac has no iOS simulator runtime")
    _, version, phones = max(found, key=lambda item: item[0])
    device = "iPhone 17" if "iPhone 17" in phones else phones[-1]
    summary(f"- Simulator: {device}, iOS {version}")
    return device, version


def selftest():
    require(is_selftest(), "TGHUB_CONFIG must be selftest")
    root = work()
    repo = root / "Telegram-iOS"
    require(PLACEHOLDER_API_HASH in prepared_variables(repo), "prepared for an app, not for the self-test")
    device, version = simulator()
    args = bazel_arguments(root, repo, selftest=True) + [
        # As Make.py's "test".
        "--build_tests_only", "--cache_test_results=no", "--test_output=all",
        f"--@build_bazel_rules_apple//apple/build_settings:ios_simulator_device={device}",
        f"--@build_bazel_rules_apple//apple/build_settings:ios_simulator_version={version}",
    ]
    print("+ " + " ".join(str(a) for a in args), flush=True)
    code = subprocess.run([str(a) for a in args], cwd=repo).returncode
    # 3: everything was built, a test failed. The build is worth keeping in the cache then too.
    if code in (0, 3) and os.environ.get("GITHUB_OUTPUT"):
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as stream:
            stream.write("built=true\n")
    summary("- Self-test: " + {0: "OK", 3: "FAILED, see the log for what does not agree"}.get(code, f"not run (bazel exit code {code})"))
    require(code == 0, "the self-test did not pass")


# ---------------------------------------------------------------- package

def built_ipa(root, repo):
    # bazel-bin follows the last build's configuration; a single build ran in this job.
    candidate = repo / "bazel-bin" / "Telegram" / "Telegram.ipa"
    require(candidate.is_file(), "bazel produced no Telegram.ipa")
    return candidate


def package():
    configuration()
    root = work()
    repo = root / "Telegram-iOS"
    require(PLACEHOLDER_API_HASH not in prepared_variables(repo), "prepared for the self-test, not for an app")
    sys.path.insert(0, str(HERE))
    import ipa
    unsigned = built_ipa(root, repo)
    # The post-build checks Make.py runs on the built IPA (private ICU and JSC functions).
    make_configuration = "debug_arm64" if configuration() == "debug" else "release_arm64"
    run([sys.executable, "-B", "-c", """
import sys
from pathlib import Path
sys.path.insert(0, str(Path.cwd() / "build-system/Make"))
import ICUImportCheck, JSCImportCheck
if ICUImportCheck.run([sys.argv[2]]) != 0 or JSCImportCheck.run(sys.argv[1], [sys.argv[2]]) != 0:
    raise SystemExit(1)
""", make_configuration, unsigned], cwd=repo)
    output = root / IPA_NAME
    result = ipa.package(unsigned, output, root / "packaging", env("TGHUB_BUNDLE_ID"))
    (root / "package.json").write_text(json.dumps(result, indent=2, sort_keys=True) + "\n")
    summary(f"- IPA `{IPA_NAME}`: {result['bytes']} bytes, SHA-256 `{result['sha256']}`, "
            f"bundle `{result['bundle_id']}`, build {result['build']}, App Group `{result['app_group']}`")


def main():
    steps = {"prepare": prepare, "build": build, "package": package, "selftest": selftest}
    require(len(sys.argv) == 2 and sys.argv[1] in steps, f"usage: build.py {'|'.join(steps)}")
    os.umask(0o022)
    steps[sys.argv[1]]()


if __name__ == "__main__":
    main()
