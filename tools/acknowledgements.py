#!/usr/bin/env python3
"""Collect the licenses of the open-source code inside Reqly.app, Reqly for Windows and Reqly for Linux.

On the Mac, Help ▸ Reqly Help ▸ Open Source Licenses shows them, and on Windows, Help › About
Reqly › Open-source licenses. The texts come from the packages SwiftPM has checked out for
ReqlyKit, from the ones Xcode has checked out for the Mac app alone, such as Sparkle, from the
copy of QuickJS-ng in core/Sources/CQuickJS, and for Windows, from the C code it alone carries:
zlib, Brotli's decoder, SQLite and BoringSSL's assembly for Windows, and from copies of the
licenses of the NuGet packages and runtimes that come with it. So build Reqly in Xcode once, and
resolve ReqlyKit's packages:

    swift package resolve --package-path core
    python3 tools/acknowledgements.py

Writes mac/Reqly/Resources/Acknowledgements.json, windows/Reqly/Assets/Acknowledgements.json and
linux/packaging/acknowledgements.json, with linux/packaging/copyright, the Linux package's
copyright file in Debian's machine-readable format; `--app mac`, `--app windows` or `--app linux`
writes one app's. Run it again after adding, removing or updating a dependency. It stops when it
meets a package, a license, or a target of ReqlyKit's or Reqly for Linux's with C code that it
doesn't know, so that a person checks what the new code asks for. `--check` only says whether the
files are up to date. tools/test_acknowledgements.py tests how Linux's list tells a file in a
package's sources that has a license of its own.

Reqly for Linux carries ReqlyKit's packages, which linux/Package.resolved pins at the same
versions, QuickJS-ng and Brotli's decoder, and Swift's runtime, with ICU, linked into its program,
and Swift's backtracer beside it. It uses the system's zlib and SQLite. Its list needs no Xcode,
so on Linux, after building the app, `--app linux --checkouts linux/.build/checkouts` writes it.
linux/scripts/package.sh checks that the toolchain is the Swift and ICU the list has, and that the
copyright file gives each file the package installs the license meant for it.

The Windows app's NuGet packages come from windows/Reqly/packages.lock.json. Microsoft's own, the
Windows App SDK with WinUI, carry Microsoft's license terms rather than an open-source license, so
the list leaves them out, and Reqly asks you to agree to those terms the first time it opens. Its
installer also puts Swift's runtime and .NET beside Reqly.exe: RUNTIMES says which versions, and
windows/scripts/package.ps1 checks that the installer carries those.

Some license texts aren't in the checkouts, so copies from their projects are kept in
tools/licenses. The licenses of the Rust libraries in Velopack's programs come from
tools/velopack_crates.py, which writes them there for the Velopack version Reqly uses. When one is missing, for example after a package moves to a newer copy of
BoringSSL, the script says where to get it.
"""
import argparse
import glob
import collections
import json
import os
import re
import subprocess
import sys
import textwrap

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUTPUT = os.path.join(ROOT, "mac", "Reqly", "Resources", "Acknowledgements.json")
WINDOWS_OUTPUT = os.path.join(ROOT, "windows", "Reqly", "Assets", "Acknowledgements.json")
LINUX_OUTPUT = os.path.join(ROOT, "linux", "packaging", "acknowledgements.json")
LINUX_COPYRIGHT = os.path.join(ROOT, "linux", "packaging", "copyright")
# The Linux app resolves the same packages as ReqlyKit, at the same versions.
LINUX_RESOLVED = os.path.join(ROOT, "linux", "Package.resolved")
REQLY_LICENSE = os.path.join(ROOT, "LICENSE")
# The Windows app's core, and the core interface it builds on, resolve the same packages as ReqlyKit,
# at the same versions.
WINDOWS_RESOLVED = os.path.join(ROOT, "windows", "ReqlyCore", "Package.resolved")
CORE_INTERFACE_RESOLVED = os.path.join(ROOT, "core-interface", "Package.resolved")
NUGET_LOCK = os.path.join(ROOT, "windows", "Reqly", "packages.lock.json")
ZLIB = os.path.join(ROOT, "core", "Sources", "CZlibBundled")
BROTLI = os.path.join(ROOT, "core", "Sources", "CBrotliBundled")
SQLITE = os.path.join(ROOT, "windows", "third-party", "sqlite")
BORINGSSL_ASM = os.path.join(ROOT, "windows", "third-party", "boringssl-asm")
# The packages Reqly for Windows builds with changes, one folder of patches each.
PATCHES = os.path.join(ROOT, "windows", "patches")
RESOLVED = os.path.join(ROOT, "core", "Package.resolved")
APP_RESOLVED = os.path.join(
    ROOT, "mac", "Reqly.xcodeproj", "project.xcworkspace", "xcshareddata", "swiftpm", "Package.resolved"
)
QUICKJS = os.path.join(ROOT, "core", "Sources", "CQuickJS")
# ReqlyKit's targets with C code. Code copied from another project usually comes as C, so a target
# that isn't listed here stops the script until someone checks where its code comes from.
C_TARGETS = {
    "CQuickJS": "QuickJS-ng, which quickjs() covers",
    "CZlib": "only a module map for the zlib the system provides",
    # Built only on Windows and Linux, so Reqly.app doesn't carry them.
    "CZlibBundled": "zlib's source, for Windows, which has no zlib of its own",
    "CBrotliBundled": "Brotli's decoder, for Windows and Linux; the Mac uses its Compression framework",
}
# The same for Reqly for Linux's own targets, in linux/Sources.
LINUX_SOURCES = os.path.join(ROOT, "linux", "Sources")
LINUX_C_TARGETS = {
    "CGtkShim": "Reqly's own C, between Swift and GTK",
    "CLinux": "Reqly's own C, for the system's calls Swift can't make",
    "CGio": "only a module map for the GIO the system provides",
    "CGtk": "only a module map for the GTK and libadwaita the system provides",
    "CGtkSource": "only a module map for the GtkSourceView the system provides",
    "CSQLite": "only a module map for the SQLite the system provides",
    "CSecret": "only a module map for the libsecret the system provides",
}
# License texts the checkouts don't carry. A copy saved here is added to its package.
EXTRA_TEXTS = os.path.join(ROOT, "tools", "licenses")
# The files in EXTRA_TEXTS that some package needs, so that left-over ones can be pointed out.
needed_texts = set()

APACHE = "Apache License 2.0"
APACHE_RLE = "Apache License 2.0 with Runtime Library Exception"
APACHE_LLVM = "Apache License 2.0 with LLVM Exceptions"
MIT = "MIT License"
BSD = "BSD 3-Clause License"
BSD_2 = "BSD 2-Clause License"
UNICODE_V3 = "Unicode License V3"
GLADMAN = "Brian Gladman 3-Clause License"
CC0 = "CC0 1.0 Universal"
# The licenses of parts of ICU: its own before Unicode's, IPADIC's dictionary, and the time zones'.
ICU_LICENSE = "ICU License"
NAIST = "NAIST 2003 License"
PUBLIC_DOMAIN = "Public domain"

# Code that a package copied from another project, under that project's license. The notice is
# the whole file, or the lines from the one matching `start` to the next one matching `end`. Its
# license is only for Linux's copyright file. `apps` are the apps whose builds have the code, all
# three unless it says.
APPS = ("mac", "windows", "linux")
LLHTTP = {"title": "llhttp", "file": "Sources/CNIOLLHTTP/LICENSE", "license": MIT}
MUSL = {
    "title": "Time calculations from musl",
    "license": MIT,
    "file": "Sources/X509/X509BaseTypes/TimeCalculations.swift",
    "start": r"Rich Felker",
    "end": r"OTHER DEALINGS IN THE SOFTWARE\.$",
}
RAILS = {
    "title": "Inflection rules from Ruby on Rails",
    "license": MIT,
    "file": "GRDB/Utils/Inflections+English.swift",
    "start": r"David Heinemeier Hansson",
    "end": r"OTHER DEALINGS IN THE SOFTWARE\.$",
}
UNICODE = {
    "title": "Unicode data",
    "license": UNICODE_V3,
    "file": "quickjs-amalgam.c",
    "start": r"^UNICODE LICENSE V3$",
    "end": r"authorization of the copyright holder\.$",
}
ATOMICS = {
    "title": "QuickJS C atomics definitions",
    "license": MIT,
    "file": "quickjs-amalgam.c",
    "start": r"^Copyright \(c\) \d{4} Marcin Kolny$",
    "end": r"^THE SOFTWARE\.$",
}
# swift-nio-http2's HPACK Huffman decoding table, a port of nghttp2's nghttp2_hd_huffman_data.c, whose
# notice and MIT terms it quotes.
NGHTTP2 = {
    "title": "Huffman decoding table from nghttp2",
    "license": MIT,
    "file": "Sources/NIOHPACK/HuffmanTables.swift",
    "start": r"^Copyright \(c\) 2013 Tatsuhiro Tsujikawa$",
    "end": r"OTHER DEALINGS IN THE SOFTWARE\.$",
}
# swift-crypto's copy of XKCP, the Keccak team's SHA-3, in Sources/CXKCP: every file's notice is the
# same waiver, but brg_endian.h's, which is Brian Gladman's. check_xkcp() checks that's still so.
# swift-crypto's Crypto builds it only where Apple's CryptoKit isn't, as its Package.swift says, so
# Reqly.app hasn't it.
XKCP_FOLDER = "Sources/CXKCP"
XKCP = {
    "title": "XKCP, in Sources/CXKCP",
    "license": CC0,
    "file": f"{XKCP_FOLDER}/FIPS202-opt64/KeccakHash.c",
    "start": r"^The eXtended Keccak Code Package \(XKCP\)$",
    "end": r"creativecommons\.org/publicdomain/zero/1\.0/$",
    "apps": ("windows", "linux"),
}
BRG_ENDIAN = {
    "title": "brg_endian.h from XKCP",
    "license": GLADMAN,
    "file": f"{XKCP_FOLDER}/FIPS202-opt64/brg_endian.h",
    "start": r"^Copyright \(c\) 1998-2008, Brian Gladman",
    "end": r"fitness for purpose\.$",
    "apps": ("windows", "linux"),
}

# Every package in Package.resolved: its license, the files that hold its license and notices, and
# the code it copied from elsewhere. Swift System is resolved for SwiftNIO but not linked; it's
# listed anyway, and Linux's copyright file says so, which linux/scripts/package.sh checks. That
# file names who holds each package's copyright, from the Copyright lines in its texts, or where
# they have none, from `holders`, as its files say. For Linux's list, check_grants() stops at a file
# in a linked package's `sources` folders, Sources unless it says, that has a license of its own, or
# a copyright statement of anyone but the authors of Apple's Swift projects and the package's own
# `authors`, unless it's one of its copied parts, or the file a `missing` text `covers`; in its BoringSSL
# or XKCP, which have checks of their own; in an `unlinked` folder, whose code Reqly for Linux's program
# doesn't have, as package.sh checks; or one of its `checked` files, which a person has read and
# found only mention a license, with why.
PACKAGES = {
    "grdb.swift": {
        "license": MIT,
        "files": ["LICENSE"],
        "copied": [RAILS],
        "sources": ["GRDB", "Sources"],
        "authors": ["Gwendal Roué"],
    },
    "swift-asn1": {"license": APACHE, "files": ["LICENSE.txt", "NOTICE.txt"]},
    "swift-atomics": {
        "license": APACHE_RLE,
        "files": ["LICENSE.txt"],
        "holders": ["Apple Inc. and the Swift project authors"],
    },
    "swift-certificates": {"license": APACHE, "files": ["LICENSE.txt", "NOTICE.txt"], "copied": [MUSL]},
    "swift-collections": {
        "license": APACHE_RLE,
        "files": ["LICENSE.txt"],
        "holders": ["Apple Inc. and the Swift project authors"],
    },
    "swift-crypto": {
        "license": APACHE,
        "files": ["LICENSE.txt", "NOTICE.txt"],
        "boringssl": "Sources/CCryptoBoringSSL",
        "copied": [XKCP, BRG_ENDIAN],
    },
    "swift-nio": {
        "license": APACHE,
        "files": ["LICENSE.txt", "NOTICE.txt"],
        "copied": [LLHTTP],
        # FreeBSD's SHA-1, which NOTICE.txt credits, under a BSD license, for NIOWebSocket alone.
        "unlinked": ["Sources/CNIOSHA1"],
        "missing": [
            {
                "title": "cpp_magic.h from uSHET",
                "why": "NOTICE.txt credits cpp_magic.h, in CNIOAtomics, to uSHET under the MIT License, but"
                " neither the checkout nor cpp_magic.h has that license's text.",
                "file": "uSHET-cpp_magic.txt",
                "covers": "Sources/CNIOAtomics/src/cpp_magic.h",
                "license": MIT,
                "source": "the uSHET Library part of"
                " https://github.com/18sg/uSHET/blob/c09e0acafd86720efe42dc15c63e0cc228244c32/LICENSE",
            }
        ],
    },
    # Its connection manager comes from gRPC Swift's NIO transport, under the Apache License 2.0, as NOTICE.txt says.
    "swift-nio-http2": {
        "license": APACHE,
        "files": ["LICENSE.txt", "NOTICE.txt"],
        "copied": [NGHTTP2],
        "authors": ["gRPC Authors"],
    },
    "swift-nio-ssl": {
        "license": APACHE,
        "files": ["LICENSE.txt", "NOTICE.txt"],
        "boringssl": "Sources/CNIOBoringSSL",
    },
    "swift-system": {
        "license": APACHE_RLE,
        "files": ["LICENSE.txt"],
        "holders": ["Apple Inc. and the Swift System project authors"],
        "linked": False,
    },
    # Only the app uses Sparkle. Its LICENSE also holds the licenses of the code it includes from
    # other projects, such as bsdiff and sais-lite.
    "sparkle": {"license": MIT, "files": ["LICENSE"]},
}

# The NuGet packages the Windows app builds with whose files go beside Reqly under an open-source
# license. Their license texts aren't in the repository's checkouts, so copies are kept in
# tools/licenses, named after the package and its version.
NUGET_LISTED = {
    # WinUI brings WebView2: Microsoft.Web.WebView2.Core.dll, its projection and WebView2Loader.dll.
    "Microsoft.Web.WebView2": {
        "name": "WebView2",
        "url": "https://aka.ms/webview",
        "license": BSD,
        "files": ["LICENSE.txt", "NOTICE.txt"],
    },
    # Velopack.dll, and the programs vpk puts beside Reqly to install it and its updates: Update.exe,
    # Setup.exe and the Reqly.exe that starts it, written in Rust, with the Rust libraries in them.
    "Velopack": {
        "name": "Velopack",
        "url": "https://velopack.io",
        "license": MIT,
        "files": ["LICENSE"],
        # The package carries no copy of its license, but the project's repository does.
        "source": "https://github.com/velopack/velopack/blob/{version}/LICENSE",
        "extra": [
            {
                "title": "The Rust libraries in its programs",
                "file": "velopack-{version}-rust.txt",
                "why": "Velopack's programs are built with Rust libraries, whose licenses that file has.",
                "source": "tools/velopack_crates.py --write, which writes it",
            }
        ],
    },
}
# The ones left out, and why.
NUGET_LEFT_OUT = {
    "Microsoft.WindowsAppSDK.Base": "used only to build",
    "Microsoft.WindowsAppSDK.Foundation": "Microsoft's license terms for the Windows App SDK",
    "Microsoft.WindowsAppSDK.InteractiveExperiences": "Microsoft's license terms for the Windows App SDK",
    "Microsoft.WindowsAppSDK.WinUI": "Microsoft's license terms for the Windows App SDK",
    "Microsoft.Windows.SDK.BuildTools": "used only to build",
    "Microsoft.Windows.SDK.BuildTools.MSIX": "used only to build",
}

# The runtimes that Reqly for Windows' installer puts beside Reqly.exe, at the versions that
# windows/scripts/package.ps1 checks it carries, and that Reqly for Linux links into its program,
# at the versions linux/scripts/package.sh checks its toolchain has. Swift's version is each app's
# own, the toolchain that builds it. Swift's Foundation carries ICU, in _FoundationICU.dll on
# Windows: at the Swift release's tag, swift-foundation-icu's
# icuSources/include/_foundation_unicode/uvernum.h says which version. Reqly reads XML with its own
# code, so it doesn't carry FoundationXML, or the libxml2 inside it.
DOTNET = "10.0.12"
WINDOWS_SWIFT = "6.4.0"
LINUX_SWIFT = "6.4.1"
ICU = "76.1"


LLVM_EXCEPTIONS = "LLVM's exceptions to the Apache License 2.0"
# uuid.c's license is the BSD 3-Clause License in words of its own, so Linux's copyright file gives it a name
# and a paragraph of its own, apart from BSD-3-clause, which has the usual words, from ICU's parts.
UUID_BSD = "BSD-3-clause-uuid"
# The parts of a text that holds other projects' licenses, as swift-foundation's NOTICE.txt and ICU's
# LICENSE do, for Linux's copyright file, which names each license they're under. A part starts after a
# line of dashes, and is the one `part` matches. Its licenses, or None for one whose code isn't in the
# runtime Reqly carries, with `left_out` naming that code; and with `text`, where in it a
# license's own text starts and ends, for that license's paragraph, with `plain` when its lines aren't
# quoted as comments, so they're kept as they are, bullets and all. A part no spec matches stops the
# script, so that a person checks what it covers, and so does one without its licenses' words.
FOUNDATION_NOTICE_PARTS = [
    {"part": r"derivation of Fabian Fett's 'Base64\.swift'", "licenses": [APACHE]},
    {
        "part": r"derivation of Daniel Lemire's 'chromiumbase64'",
        "licenses": [BSD_2],
        "text": (BSD_2, r"^Redistribution and use in source and binary forms", r"SUCH DAMAGE\.$"),
    },
    {"part": r"derivation of Nick Galbreath's 'base64'", "licenses": [MIT]},
]
# swift-foundation-icu carries ICU4C's library, with its data and the word break dictionaries, but not
# nlohmann/json, which ICU4C uses only outside its library, or its build's files, as Swift's
# lib_FoundationICU.a shows.
ICU_LICENSE_PARTS = [
    {"part": r"^UNICODE LICENSE V3$", "licenses": [UNICODE_V3]},
    {"part": r"^Third-Party Software Licenses$", "licenses": []},
    {
        "part": r"^ICU License - ICU 1\.8\.1 to ICU 57\.1$",
        "licenses": [ICU_LICENSE],
        "text": (ICU_LICENSE, r"^Permission is hereby granted", r"^of the copyright holder\.$"),
    },
    {
        "part": r"^Chinese/Japanese Word Break Dictionary Data \(cjdict\.txt\)$",
        "licenses": [BSD, NAIST],
        "text": (
            NAIST,
            r"Use, reproduction, and distribution of this software",
            r"as far as the program is concerned\.$",
        ),
    },
    {"part": r"^Lao Word Break Dictionary Data \(laodict\.txt\)$", "licenses": [BSD_2]},
    {"part": r"^Burmese Word Break Dictionary Data \(burmesedict\.txt\)$", "licenses": [BSD]},
    {
        "part": r"^Time Zone Database$",
        "licenses": [PUBLIC_DOMAIN],
        "text": (PUBLIC_DOMAIN, r"^ICU uses the public domain data", r"Database section 7\.$"),
    },
    {
        "part": r"^Google double-conversion$",
        "licenses": [BSD],
        "text": (BSD, r"^Redistribution and use in source and binary forms", r"SUCH DAMAGE\.$"),
        "plain": True,
    },
    {
        "part": r"^JSON parsing library \(nlohmann/json\)$",
        "licenses": None,
        "left_out": "nlohmann/json",
    },
    {
        "part": r"^File: aclocal\.m4 \(only for ICU4C\)$",
        "licenses": None,
        "left_out": "aclocal.m4",
    },
    {
        "part": r"^File: config\.guess \(only for ICU4C\)$",
        "licenses": None,
        "left_out": "config.guess",
    },
    {
        "part": r"^File: install-sh \(only for ICU4C\)$",
        "licenses": None,
        "left_out": "install-sh",
    },
]


def swift_runtime(version, about):
    """Swift's runtime at `version`, with what an app says it carries, and the texts of the code in it that
    has a license of its own: uuid.c, in swift-corelibs-foundation, and the copy of it in swift-foundation,
    with the same notice, which asks for its notice to go with the program; and the code from LLVM in its
    standard library, LLVMSupport, and in Linux's backtracer, under the Apache License 2.0 with LLVM's
    exceptions, which ask for no notice in a program it's compiled into, but which the list names all the
    same. The Mac's list has none, as macOS has Swift's runtime."""
    return {
        "name": "Swift",
        "version": version,
        "url": "https://www.swift.org",
        "license": APACHE_RLE,
        "about": ("Swift's runtime", about),
        "holders": ["Apple Inc. and the Swift project authors"],
        "texts": [
            {
                "title": "LICENSE.txt",
                "file": f"swift-{version}-LICENSE.txt",
                "source": f"https://github.com/swiftlang/swift/blob/swift-{version}-RELEASE/LICENSE.txt",
            },
            {
                "title": "swift-foundation's NOTICE.txt",
                "file": f"swift-foundation-{version}-NOTICE.txt",
                "source": f"https://github.com/swiftlang/swift-foundation/blob/swift-{version}-RELEASE/NOTICE.txt",
                "parts": FOUNDATION_NOTICE_PARTS,
            },
            {
                "title": "uuid.c, in swift-corelibs-foundation and swift-foundation",
                "file": f"swift-corelibs-foundation-{version}-uuid.txt",
                "source": "the notice at the top of https://github.com/swiftlang/swift-corelibs-foundation/blob/"
                f"swift-{version}-RELEASE/Sources/CoreFoundation/uuid.c, uncommented, without its"
                " %Begin-Header% and %End-Header% lines",
                "license": BSD,
                "dep5": UUID_BSD,
            },
            {
                "title": LLVM_EXCEPTIONS,
                "file": f"llvm-project-{version}-LLVM-exceptions.txt",
                "source": "the LLVM Exceptions part of https://github.com/swiftlang/llvm-project/blob/"
                f"swift-{version}-RELEASE/LICENSE.TXT",
                "license": APACHE_LLVM,
            },
        ],
    }


ICU_RUNTIME = {
    "name": "ICU",
    "version": ICU,
    "url": "https://icu.unicode.org",
    "license": UNICODE_V3,
    "texts": [
        {
            "title": "LICENSE",
            "file": f"icu-{ICU}-LICENSE.txt",
            "source": f"https://github.com/unicode-org/icu/blob/release-{ICU.replace('.', '-')}/LICENSE",
            "parts": ICU_LICENSE_PARTS,
        }
    ],
    # For Linux's copyright file, whose paragraph for lib_FoundationICU.a comes after Swift's: that file also
    # has swift-foundation-icu's own code, such as Apple's ualoc.cpp, and icu_packaged_data.cpp, which holds
    # ICU's data, under swift-foundation-icu's LICENSE.md, Swift's license. The list has them in Swift's entry.
    "also": {
        "license": APACHE_RLE,
        "holders": ["Apple Inc. and the Swift project authors"],
        "comment": "Swift's Foundation carries ICU in lib_FoundationICU.a, built from swift-foundation-icu. That"
        " file also has swift-foundation-icu's own code, such as Apple's additions to ICU and the file that"
        " holds ICU's data, which is under Swift's license, the Apache License 2.0 with the Runtime Library"
        " Exception.",
    },
}
# Each runtime's license and notices, saved in tools/licenses, and where they come from.
RUNTIMES = [
    {
        "name": ".NET",
        "version": DOTNET,
        "url": "https://dot.net",
        "license": MIT,
        "texts": [
            {
                "title": title,
                "file": f"microsoft.netcore.app.runtime.win-x64-{DOTNET}-{title}",
                "source": f"%USERPROFILE%\\.nuget\\packages\\microsoft.netcore.app.runtime.win-x64\\{DOTNET}\\{title}"
                " on a PC that packaged Reqly",
            }
            for title in ("LICENSE.TXT", "THIRD-PARTY-NOTICES.TXT")
        ],
    },
    swift_runtime(
        WINDOWS_SWIFT,
        "Reqly for Windows carries Swift's runtime, from the Swift project: the standard library, from"
        " swift and swift-experimental-string-processing, Dispatch, from swift-corelibs-libdispatch, and"
        " Foundation, from swift-corelibs-foundation, swift-foundation and swift-foundation-icu. Each is"
        " under the license in LICENSE.txt, but for code that came from elsewhere: swift-foundation's"
        " NOTICE.txt names the code it took from other projects, with their licenses; uuid.c, in"
        " swift-corelibs-foundation and swift-foundation, has a license of its own; and the standard library"
        " has code from the LLVM project, under the Apache License 2.0 with LLVM's exceptions to it, below."
        " Foundation also carries ICU, which this list has on its own.",
    ),
    ICU_RUNTIME,
]
LINUX_RUNTIMES = [
    swift_runtime(
        LINUX_SWIFT,
        "Reqly for Linux carries Swift's runtime, from the Swift project, linked into its program: the"
        " standard library, from swift and swift-experimental-string-processing, Dispatch, with"
        " BlocksRuntime, from swift-corelibs-libdispatch, and Foundation, from swift-corelibs-foundation,"
        " swift-foundation, swift-foundation-icu and swift-collections, whose collections Foundation has as"
        " _FoundationCollections. Beside the program is Swift's backtracer, swift-backtrace, from swift,"
        " which writes a report when Reqly crashes. Each is under the license in LICENSE.txt, but for code"
        " that came from elsewhere: swift-foundation's NOTICE.txt names the code it took from other"
        " projects, with their licenses; uuid.c, in swift-corelibs-foundation and swift-foundation, has a"
        " license of its own; and the standard library and the backtracer have code from the LLVM project,"
        " under the Apache License 2.0 with LLVM's exceptions to it, below. Foundation also carries ICU,"
        " which this list has on its own.",
    ),
    ICU_RUNTIME,
]

# The licenses BoringSSL's files carry: how each one's notice starts and ends.
BORINGSSL_LICENSES = {
    "isc": (r"Permission to use, copy, modify, and/or distribute", r"PERFORMANCE OF THIS SOFTWARE\."),
    "openssl": (r"Licensed under the OpenSSL license", r"license\.html"),
    "apache": (r"Licensed under the Apache License, Version 2\.0", r"limitations under the License\."),
}
BORINGSSL_INTRODUCTIONS = {
    "isc": "Files written for BoringSSL have these copyright notices and the ISC license:",
    "openssl": "Files that come from OpenSSL have these copyright notices and the OpenSSL license:",
    "apache": "Its files have these copyright notices, under the Apache License 2.0 in LICENSE.txt:",
}
SOURCE_EXTENSIONS = (".c", ".cc", ".cpp", ".h", ".inc", ".S")


class Problem(Exception):
    pass


def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read()


def tidy(text):
    """The text without trailing spaces, or blank lines at either end."""
    lines = [line.rstrip() for line in text.replace("\r\n", "\n").split("\n")]
    while lines and not lines[0]:
        lines.pop(0)
    while lines and not lines[-1]:
        lines.pop()
    return "\n".join(lines)


def uncomment(line):
    """A line of source code without its comment markers."""
    line = re.sub(r"^\s*(/\*+|\*/|\*|//+|#|;|@)? ?", "", line)
    return re.sub(r"\s*\*/\s*$", "", line).rstrip()


def cut(text, start, end, origin, plain=False):
    """The lines of `text` from the one matching `start` to the next one matching `end`, uncommented, or with
    `plain`, as they are."""
    lines = text.split("\n") if plain else [uncomment(line) for line in text.split("\n")]
    first = next((i for i, line in enumerate(lines) if re.search(start, line)), None)
    if first is None:
        raise Problem(f"{origin} has no line matching {start!r}. Check what it copies now.")
    last = next((i for i in range(first, len(lines)) if re.search(end, lines[i])), None)
    if last is None:
        raise Problem(f"{origin} has no line matching {end!r} after {start!r}. Check what it copies now.")
    return tidy("\n".join(lines[first : last + 1]))


def copied(folder, part):
    path = os.path.join(folder, part["file"])
    if "start" not in part:
        return {"title": part["title"], "text": tidy(read(path))}
    return {"title": part["title"], "text": cut(read(path), part["start"], part["end"], path)}


def has_license(license, text):
    """Whether `text` has the words of `license`."""
    # Some copies space their words differently.
    flat = " ".join(text.split())
    apache = "Apache License" in text and "Version 2.0, January 2004" in text
    exception = "Runtime Library Exception" in text
    redistribution = "Redistribution and use in source and binary forms, with or without modification" in flat
    endorse = "endorse or promote products derived from this software" in flat
    expected = {
        APACHE: apache and not exception,
        APACHE_RLE: apache and exception,
        # LLVM's exceptions alone, which follow the Apache License 2.0 in LLVM's LICENSE.TXT.
        APACHE_LLVM: "LLVM Exceptions to the Apache 2.0 License" in text,
        MIT: "Permission is hereby granted, free of charge" in flat,
        BSD: redistribution and endorse,
        BSD_2: redistribution and not endorse and "Redistributions in binary form must reproduce" in flat,
        UNICODE_V3: "UNICODE LICENSE V3" in text,
        ICU_LICENSE: "COPYRIGHT AND PERMISSION NOTICE" in text and "Permission is hereby granted" in flat,
        NAIST: "Nara Institute of Science and Technology" in flat
        and "Use, reproduction, and distribution of this software is permitted" in flat,
        PUBLIC_DOMAIN: "public domain" in flat,
    }
    return expected[license]


def check_license(name, license, text):
    if not has_license(license, text):
        raise Problem(f"{name}'s license is no longer the {license}. Check it, then update PACKAGES.")


def license_parts(text, parts, origin):
    """The parts of `text`, a text that holds other projects' licenses, each with its spec from `parts`: see
    FOUNDATION_NOTICE_PARTS. Stops at a part no spec matches, or more than one does, at one without the
    words of a license its spec gives it, and at a spec no part matches."""
    found = []
    for piece in re.split(r"^-{3,}$", text, flags=re.MULTILINE):
        if not piece.strip():
            continue
        specs = [spec for spec in parts if re.search(spec["part"], piece, re.MULTILINE)]
        if len(specs) != 1:
            first = tidy(piece).split("\n")[0]
            raise Problem(
                f"{origin} has a part this script doesn't know, which starts {first!r}. Check what it covers,"
                " then add it to its parts in tools/acknowledgements.py."
            )
        # Its words without the comment markers that some of them quote them in.
        words = "\n".join(re.sub(r"^(\s*(/\*+|\*/|\*|//+|#))+", "", line) for line in piece.split("\n"))
        for license in specs[0]["licenses"] or []:
            if not has_license(license, words):
                raise Problem(f"{origin}'s part {specs[0]['part']!r} is no longer under the {license}. Check it.")
        found.append((piece, specs[0]))
    for spec in parts:
        if [part for _, part in found].count(spec) != 1:
            raise Problem(f"{origin} has no part {spec['part']!r}, or more than one. Check it, then update its parts.")
    return found


def extra_text(name, missing, warnings, required=False):
    """A license text the checkouts don't carry, if someone saved a copy in tools/licenses. With `required`,
    one that's missing stops the script, rather than leaving the list without it."""
    needed_texts.add(missing["file"])
    path = os.path.join(EXTRA_TEXTS, missing["file"])
    if os.path.exists(path):
        return {"title": missing["title"], "text": tidy(read(path))}
    where = f"{missing['why']} To add it, save it as {os.path.relpath(path, ROOT)}, from {missing['source']}"
    if required:
        raise Problem(f"{name}: {where}")
    warnings.append(f"{name}: {where}")
    return None


def boringssl(name, folder, warnings, required=False):
    """What a package's copy of BoringSSL needs: who holds its files, and the licenses they gave. With
    `required`, a text of theirs missing from tools/licenses stops the script."""
    match = re.search(r"at revision ([0-9a-f]{40})", read(os.path.join(folder, "hash.txt")))
    if not match:
        raise Problem(f"{folder}/hash.txt doesn't say which BoringSSL revision it holds")
    revision = match.group(1)

    holders = {kind: collections.Counter() for kind in BORINGSSL_LICENSES}
    notices = {kind: {} for kind in BORINGSSL_LICENSES}
    for directory, subdirectories, files in os.walk(folder):
        subdirectories.sort()
        for filename in sorted(files):
            if not filename.endswith(SOURCE_EXTENSIONS):
                continue
            path = os.path.join(directory, filename)
            with open(path, encoding="utf-8", errors="replace") as f:
                head = f.read(6000)
            if re.search(r"(SwiftNIO|SwiftCrypto) project authors", head):
                continue  # The package's own files.
            lines = [uncomment(line) for line in head.split("\n")]
            flat = " ".join(" ".join(lines).split())
            kinds = [kind for kind, (start, _) in BORINGSSL_LICENSES.items() if re.search(start, flat)]
            copyrights = [line for line in lines if line.startswith("Copyright")]
            if len(kinds) != 1:
                if kinds or copyrights:
                    raise Problem(f"{path} has a license this script doesn't know. Check it.")
                continue  # Generated, or in the public domain.
            kind = kinds[0]
            holders[kind].update(copyrights)
            notice = cut(head, *BORINGSSL_LICENSES[kind], path)
            # Assembly files wrap the same words differently, so compare the words alone.
            notices[kind].setdefault(" ".join(notice.split()), notice)

    sections = [f"{name} includes BoringSSL (https://boringssl.googlesource.com/boringssl) at revision {revision}."]
    for kind, introduction in BORINGSSL_INTRODUCTIONS.items():
        if not holders[kind]:
            continue
        if len(notices[kind]) != 1:
            raise Problem(f"{folder}: the files under the {kind} license word it differently. Check them.")
        sections.append(introduction)
        sections.append("\n".join(by_holder(holders[kind])))
        if kind != "apache":
            sections.append(next(iter(notices[kind].values())))
    has_fiat = os.path.isdir(os.path.join(folder, "third_party", "fiat"))
    if has_fiat:
        sections.append(
            "It also includes code from the fiat-crypto project (https://github.com/mit-plv/fiat-crypto),"
            " in third_party/fiat."
        )

    result = [{"title": "BoringSSL", "text": "\n\n".join(sections)}]
    missing = []
    if holders["openssl"]:
        missing.append(
            {
                "title": "BoringSSL's LICENSE",
                "why": "The BoringSSL files that come from OpenSSL point to BoringSSL's LICENSE for the OpenSSL"
                " license, and the checkout has no copy of it.",
                "file": f"boringssl-{revision}-LICENSE.txt",
                "source": f"https://boringssl.googlesource.com/boringssl/+/{revision}/LICENSE",
            }
        )
    if has_fiat:
        missing.append(
            {
                "title": "fiat-crypto's LICENSE",
                "why": "BoringSSL's fiat-crypto code has no license text in the checkout.",
                "file": f"boringssl-{revision}-fiat-LICENSE.txt",
                "source": f"https://boringssl.googlesource.com/boringssl/+/{revision}/third_party/fiat/LICENSE",
            }
        )
    for part in missing:
        text = extra_text(name, part, warnings, required)
        if text:
            result.append(text)
    return result


def by_holder(copyrights):
    """Copyright lines, the holder with the most files first, and each holder's years in order."""
    files = collections.Counter()
    for line, count in copyrights.items():
        files[holder(line)] += count
    return sorted(copyrights, key=lambda line: (-files[holder(line)], holder(line), line))


def holder(line):
    return " ".join(re.sub(r"[\d,-]+", " ", line).split()).lower()


def copyright_lines(text):
    """The copyright statements in a text, each on one line. A statement may sit behind comment markers, as the
    notices quoted in ICU's license do, and go on to the lines after it: ones it's inside the parentheses of,
    ones indented further, and ones that start with "and". A sentence about copyright, such as "Copyright
    remains Eric Young's", isn't one."""
    rows = []
    for line in text.split("\n"):
        markers = re.match(r"(\s|/\*+|\*/|\*|//+|#|;)*", line).end()
        words = " ".join(re.sub(r"\s*\*/\s*$", "", line[markers:]).split())
        rows.append((len(line[:markers].expandtabs()), words))
    statements = []
    for number, (indent, statement) in enumerate(rows):
        if not re.match(r"Copyright\b", statement) or re.match(r"Copyright [a-z]", statement):
            continue
        if "[yyyy]" in statement:
            continue
        for following, words in rows[number + 1 :]:
            open_parenthesis = statement.count("(") > statement.count(")")
            goes_on = open_parenthesis or following > indent or words.startswith("and ")
            if not words or words.startswith("Copyright") or not goes_on:
                break
            statement = f"{statement} {words}"
        if statement.count("(") > statement.count(")"):
            raise Problem(f"A copyright statement doesn't close its parentheses: {statement}. Check it.")
        statements.append(statement)
    return statements


def pins(path):
    with open(path, encoding="utf-8") as f:
        return {pin["identity"]: pin for pin in json.load(f)["pins"]}


def check_xkcp(name, folder):
    """Stops at a file in a package's copy of XKCP whose notice isn't XKCP's waiver, brg_endian.h's or the
    package's own."""
    for directory, subdirectories, files in os.walk(os.path.join(folder, XKCP_FOLDER)):
        subdirectories.sort()
        for filename in sorted(files):
            path = os.path.join(directory, filename)
            with open(path, encoding="utf-8", errors="replace") as f:
                flat = " ".join(f.read().split())
            kinds = [
                "has waived all copyright" in flat,
                path.endswith(BRG_ENDIAN["file"]) and "Brian Gladman" in flat,
                "SwiftCrypto project authors" in flat,
            ]
            if kinds.count(True) != 1 and re.search(r"copyright|licen[cs]e", flat, re.I):
                raise Problem(
                    f"{name}'s {os.path.relpath(path, folder)} has a notice this script doesn't know. Check it, then"
                    " update XKCP and BRG_ENDIAN."
                )


# What says a file in a package's sources is under a license of its own, so that its notice would have to go in
# the list. Apple's Swift projects put their code under the Apache License 2.0, with or without the Runtime
# Library Exception, whose texts the list carries, and their headers say so and name Apple Inc. and the
# project's authors. Anything else counts: a grant's own words, as MIT's, BSD's, ISC's, zlib's, CC0's and
# LLVM's exceptions have; a dedication to the public domain, or a disclaimer of copyright, as SQLite's, though
# not the words "public domain" alone; a license's name, as "Licensed under", a LICENSE: line, or the name of a
# copyleft license gives it; and a pointer to one, as "governed by a BSD-style license" is. SPDX tags are read
# on their own, by SPDX_ALLOWED, and copyright statements by their holders, by OWN_HOLDERS.
OTHER_LICENSE = re.compile(
    r"(?i:permission is hereby granted|redistribution and use in source and binary forms|permission to use, copy"
    r"|permission is granted to anyone|waived all copyright|LLVM exceptions"
    r"|\b(?:placed|released|dedicated|put)\s+(?:\S+\s+){0,3}?(?:in|into|to)\s+the\s+public[\s-]+domain"
    r"|\b(?:is|are)\s+(?:in\s+the\s+)?public[\s-]+domain\b|public[\s-]+domain\s+dedication|disclaims?\s+copyright"
    r"|licen[cs]ed\s+under\s+(?!(?:the\s+)?apache\s+license)"
    r"|GNU\s+(?:lesser\s+|library\s+|affero\s+)?general\s+public\s+licen[cs]e|mozilla\s+public\s+licen[cs]e"
    r"|eclipse\s+public\s+licen[cs]e|boost\s+software\s+licen[cs]e|creative\s+commons|\bunlicense\b"
    r"|\b(?:MIT|BSD|ISC|zlib|X11|Expat)[\s-]+(?:style\s+)?licen[cs]e"
    r"|governed\s+by\s+(?:a|an|the)\b[^.;]{0,40}\blicen[cs]e)"
    r"|\b(?:LICEN[CS]E|Licen[cs]e):"
)
# The SPDX tags a package's file may have without a license of its own: the Apache License 2.0's, with or
# without Swift's exception, and the package's own license's.
SPDX_ALLOWED = {"Apache-2.0", "Apache-2.0 WITH Swift-exception"}
SPDX_IDS = {APACHE: "Apache-2.0", APACHE_RLE: "Apache-2.0 WITH Swift-exception", MIT: "MIT"}
# Whose copyright statements a package's own files may carry: the authors of any of Apple's Swift projects,
# whose code they share under the Apache License 2.0, and a package's own `authors`, from PACKAGES.
OWN_HOLDERS = r"Apple Inc\. and the [\w ]+ project authors"
YEARS = r"Copyright\s*(?:\([cC]\)|©)?\s*(?:(?:\d{4}|YEARS)\s*[-–,]?\s*)*"


def license_of_its_own(spec, text):
    """What in a file's text says it has a license of its own, other than its package's, or None."""
    words = " ".join(" ".join(uncomment(line) for line in text.split("\n")).split())
    match = OTHER_LICENSE.search(words)
    if match:
        return f"it says {words[match.start() : match.start() + 80]!r}"
    allowed = SPDX_ALLOWED | {SPDX_IDS.get(spec["license"])}
    for tag in re.findall(r"SPDX-License-Identifier:\s*(.*?)\s*(?:\*/.*)?$", text, re.MULTILINE):
        if tag not in allowed:
            return f"its SPDX tag is {tag}"
    holders = [OWN_HOLDERS] + [re.escape(author) for author in spec.get("authors", [])]
    try:
        statements = copyright_lines(text)
    except Problem as problem:
        return str(problem)
    for statement in statements:
        holder = re.sub(rf"^{YEARS}", "", statement)
        if not any(re.match(pattern, holder) for pattern in holders):
            return f"it says {statement!r}"
    return None


def check_grants(name, folder, spec):
    """Stops at a file in a package's sources that has a license of its own, or someone else's copyright, unless
    PACKAGES has it: as one of its copied parts, or a missing text's `covers`, in its BoringSSL or XKCP, which
    have checks of their own, in a folder it doesn't link, or among its `checked` files, which a person has
    read and found only mention a license or a holder."""
    known = {part["file"] for part in copied_parts(spec, "linux")}
    known |= {part["covers"] for part in spec.get("missing", []) if "covers" in part}
    known |= set(spec.get("checked", {}))
    skipped = spec.get("unlinked", []) + ([spec["boringssl"]] if "boringssl" in spec else [])
    if XKCP in copied_parts(spec, "linux"):
        skipped.append(XKCP_FOLDER)
    for sources in spec.get("sources", ["Sources"]):
        for directory, subdirectories, files in os.walk(os.path.join(folder, sources)):
            relative = os.path.relpath(directory, folder)
            if any(relative == skip or relative.startswith(skip + "/") for skip in skipped):
                subdirectories[:] = []
                continue
            subdirectories.sort()
            for filename in sorted(files):
                path = f"{relative}/{filename}"
                if path in known:
                    continue
                with open(os.path.join(directory, filename), encoding="utf-8", errors="replace") as f:
                    why = license_of_its_own(spec, f.read())
                if why:
                    raise Problem(
                        f"{name}'s {path} may have a license of its own, which the list doesn't carry: {why}. Check"
                        f" it, then add it to {name}'s parts in PACKAGES, or its unlinked folders, or, when it only"
                        " mentions a license or names one of the package's own authors, to its checked files or"
                        " its authors."
                    )


def copied_parts(spec, app):
    """The parts a package copied from other projects that `app`'s build has."""
    return [part for part in spec.get("copied", []) if app in part.get("apps", APPS)]


def package(identity, pin, checkouts, warnings, app):
    """A package of Package.resolved's, as `app`'s list has it: mac, windows or linux."""
    linux = app == "linux"
    if identity not in PACKAGES:
        raise Problem(
            f"Package.resolved has {identity}, which this script doesn't know. Check its license and"
            " the code it copies from other projects, then add it to PACKAGES."
        )
    spec = PACKAGES[identity]
    url = re.sub(r"\.git$", "", pin["location"])
    name = url.rstrip("/").split("/")[-1]
    folder = os.path.join(checkouts, name)
    if not os.path.isdir(folder):
        raise Problem(f"There's no checkout of {name} in {checkouts}. Resolve the packages first.")
    head = subprocess.run(
        ["git", "-C", folder, "rev-parse", "HEAD"], capture_output=True, text=True, check=True
    ).stdout.strip()
    if head != pin["state"]["revision"]:
        raise Problem(f"The checkout of {name} isn't the revision Package.resolved pins. Resolve the packages again.")

    notices = [{"title": filename, "text": tidy(read(os.path.join(folder, filename)))} for filename in spec["files"]]
    check_license(name, spec["license"], notices[0]["text"])
    notices += [copied(folder, part) for part in copied_parts(spec, app)]
    if linux and spec.get("linked", True):
        check_grants(name, folder, spec)
    if XKCP in copied_parts(spec, app):
        check_xkcp(name, folder)
    # Linux's list stops at a text missing from tools/licenses, as each is on the web, rather than leave it out.
    if "boringssl" in spec:
        notices += boringssl(name, os.path.join(folder, spec["boringssl"]), warnings, required=linux)
    for part in spec.get("missing", []):
        text = extra_text(name, part, warnings, required=linux)
        if text:
            notices.append(text)
    version = pin["state"].get("version") or pin["state"]["revision"][:12]
    return {"name": name, "version": version, "url": url, "license": spec["license"], "notices": notices}


def newest_xcode_checkouts():
    """The newest checkouts Xcode made for Reqly, which hold the packages only the app uses."""
    folders = glob.glob(os.path.expanduser("~/Library/Developer/Xcode/DerivedData/Reqly-*/SourcePackages/checkouts"))
    return max(folders, key=os.path.getmtime) if folders else ""


def check_c_targets(linux):
    """Stops at a ReqlyKit target that has C code or a license file but isn't in C_TARGETS, or with `linux`,
    at a target of Reqly for Linux's own that isn't in LINUX_C_TARGETS."""
    folders = [(os.path.dirname(QUICKJS), C_TARGETS, "C_TARGETS")]
    if linux:
        folders.append((LINUX_SOURCES, LINUX_C_TARGETS, "LINUX_C_TARGETS"))
    for sources, known, name in folders:
        for target in sorted(os.listdir(sources)):
            if target in known or not os.path.isdir(os.path.join(sources, target)):
                continue
            for _, _, files in os.walk(os.path.join(sources, target)):
                for filename in files:
                    if filename.endswith((".c", ".cc", ".cpp", ".h", ".m", ".mm", ".S")) or re.match(
                        r"(LICENSE|COPYING|NOTICE)", filename, re.I
                    ):
                        raise Problem(
                            f"{os.path.relpath(sources, ROOT)}/{target} has {filename}, which may come from"
                            f" another project. Check its license, then add the target to {name}."
                        )


def quickjs():
    """QuickJS-ng, which ReqlyKit carries in CQuickJS rather than as a package."""
    header = read(os.path.join(QUICKJS, "include", "quickjs.h"))
    parts = [re.search(rf"#define QJS_VERSION_{part} (\d+)", header) for part in ("MAJOR", "MINOR", "PATCH")]
    if not all(parts):
        raise Problem("CQuickJS/include/quickjs.h doesn't say which version it is")
    license = tidy(read(os.path.join(QUICKJS, "LICENSE")))
    check_license("QuickJS-ng", MIT, license)
    return {
        "name": "QuickJS-ng",
        "version": ".".join(part.group(1) for part in parts),
        "url": "https://github.com/quickjs-ng/quickjs",
        "license": MIT,
        "notices": [{"title": "LICENSE", "text": license}] + [copied(QUICKJS, part) for part in (UNICODE, ATOMICS)],
    }


def zlib():
    """zlib, which the core carries in CZlibBundled for Windows, the one system without its own."""
    match = re.search(r'#define ZLIB_VERSION "([^"]+)"', read(os.path.join(ZLIB, "include", "zlib.h")))
    if not match:
        raise Problem("CZlibBundled/include/zlib.h doesn't say which version it is")
    license = tidy(read(os.path.join(ZLIB, "LICENSE")))
    if "Permission is granted to anyone to use this software for any purpose" not in license:
        raise Problem("zlib's license is no longer the zlib License. Check it, then update zlib().")
    return {
        "name": "zlib",
        "version": match.group(1),
        "url": "https://zlib.net",
        "license": "zlib License",
        "notices": [{"title": "LICENSE", "text": license}],
    }


def brotli():
    """Brotli's decoder, which the core carries in CBrotliBundled for Windows and Linux."""
    header = read(os.path.join(BROTLI, "common", "version.h"))
    parts = [re.search(rf"#define BROTLI_VERSION_{part} (\d+)", header) for part in ("MAJOR", "MINOR", "PATCH")]
    if not all(parts):
        raise Problem("CBrotliBundled/common/version.h doesn't say which version it is")
    license = tidy(read(os.path.join(BROTLI, "LICENSE")))
    check_license("Brotli", MIT, license)
    return {
        "name": "Brotli",
        "version": ".".join(part.group(1) for part in parts),
        "url": "https://github.com/google/brotli",
        "license": MIT,
        "notices": [{"title": "LICENSE", "text": license}],
    }


def sqlite():
    """SQLite, which Reqly for Windows carries, since Windows has none to build against."""
    header = read(os.path.join(SQLITE, "sqlite3.h"))
    match = re.search(r'#define SQLITE_VERSION\s+"([^"]+)"', header)
    if not match:
        raise Problem("windows/third-party/sqlite/sqlite3.h doesn't say which version it is")
    # In place of a license, SQLite's files carry a blessing, in comments that start with **.
    lines = [re.sub(r"^\*\*\s?", "", line).rstrip() for line in header.split("\n")]
    first = next((i for i, line in enumerate(lines) if line.startswith("The author disclaims copyright")), None)
    last = next((i for i, line in enumerate(lines) if "never taking more than you give." in line), None)
    if first is None or last is None or last < first:
        raise Problem("windows/third-party/sqlite/sqlite3.h no longer puts SQLite in the public domain. Check it.")
    return {
        "name": "SQLite",
        "version": match.group(1),
        "url": "https://sqlite.org",
        "license": "Public domain",
        "notices": [{"title": "sqlite3.h", "text": tidy("\n".join(lines[first : last + 1]))}],
    }


def windows_boringssl(nio_ssl):
    """Says that on Windows, BoringSSL's assembly comes from windows/third-party, at NIOSSL's revision."""
    revision = read(os.path.join(BORINGSSL_ASM, "REVISION")).strip()
    notice = next(notice for notice in nio_ssl["notices"] if notice["title"] == "BoringSSL")
    if f"at revision {revision}." not in notice["text"]:
        raise Problem(
            f"windows/third-party/boringssl-asm is BoringSSL at {revision}, but NIOSSL's copy isn't. Update"
            " the assembly to NIOSSL's revision, as its README says."
        )
    notice["text"] += (
        "\n\nOn Windows, Reqly also builds BoringSSL's x86-64 assembly for Windows, from the same revision,"
        " which it keeps in windows/third-party/boringssl-asm."
    )


def windows_patches(packages):
    """Says which packages Reqly for Windows builds with changes, as their license asks: windows/patches has them."""
    resolved = pins(RESOLVED)
    for name in sorted(os.listdir(PATCHES)):
        if not os.path.isdir(os.path.join(PATCHES, name)):
            continue
        package = next((package for package in packages if package["name"] == name), None)
        if package is None:
            raise Problem(f"windows/patches/{name} changes a package that Reqly for Windows doesn't have.")
        # The patches are for one version: the one ReqlyKit pins, so that Windows builds it too.
        version, revision, _ = read(os.path.join(PATCHES, name, "VERSION")).split()
        if resolved[name]["state"]["revision"] != revision:
            raise Problem(
                f"windows/patches/{name} is for {name} {version}, but ReqlyKit pins"
                f" {resolved[name]['state'].get('version')}. Update the patches, as windows/patches/README.md says."
            )
        package["notices"].append(
            {
                "title": "Changes for Windows",
                "text": f"On Windows, Reqly builds {name} with changes for Windows that its releases don't have"
                " yet: fixes from open pull requests, and Reqly's own. They're in Reqly's repository, in"
                f" windows/patches/{name}, each saying where it comes from.",
            }
        )


def nuget_packages(warnings):
    """The Windows app's NuGet packages whose files go beside Reqly under an open-source license."""
    with open(NUGET_LOCK, encoding="utf-8") as f:
        lock = json.load(f)
    versions = {}
    for packages in lock["dependencies"].values():
        for identity, info in packages.items():
            if info.get("type") != "Project":
                versions[identity] = info["resolved"]
    listed = []
    for identity, version in sorted(versions.items()):
        if identity in NUGET_LEFT_OUT:
            continue
        if identity not in NUGET_LISTED:
            raise Problem(
                f"windows/Reqly/packages.lock.json has {identity}, which this script doesn't know. Check its"
                " license and which of its files go beside Reqly, then add it to NUGET_LISTED or NUGET_LEFT_OUT."
            )
        spec = NUGET_LISTED[identity]
        notices = []
        for filename in spec["files"]:
            text = extra_text(
                identity,
                {
                    "title": filename,
                    "why": f"The repository has no copy of {filename} from the {identity} {version} package.",
                    "file": f"{identity.lower()}-{version}-{filename}",
                    "source": spec["source"].format(version=version)
                    if "source" in spec
                    else f"%USERPROFILE%\\.nuget\\packages\\{identity.lower()}\\{version}\\{filename} on a PC that"
                    f" built Reqly, or the package at https://www.nuget.org/packages/{identity}/{version}",
                },
                warnings,
            )
            if text:
                notices.append(text)
        for extra in spec.get("extra", []):
            text = extra_text(identity, {**extra, "file": extra["file"].format(version=version)}, warnings)
            if text:
                notices.append(text)
        if notices and notices[0]["title"] == spec["files"][0]:
            check_license(spec["name"], spec["license"], notices[0]["text"])
        listed.append(
            {"name": spec["name"], "version": version, "url": spec["url"], "license": spec["license"], "notices": notices}
        )
    return listed


def runtimes(specs, warnings, required=False):
    """The runtimes an app carries, from `specs`: for Windows, .NET, and Swift's, with ICU. With `required`,
    every text must be in tools/licenses."""
    listed = []
    for spec in specs:
        notices = [{"title": spec["about"][0], "text": spec["about"][1]}] if "about" in spec else []
        texts = [
            extra_text(
                spec["name"],
                {
                    "title": text["title"],
                    "why": f"The repository has no copy of {text['title']} from {spec['name']} {spec['version']}.",
                    "file": text["file"],
                    "source": text["source"],
                },
                warnings,
                required,
            )
            for text in spec["texts"]
        ]
        # The first text is the license, and others may name theirs.
        if texts[0]:
            check_license(spec["name"], spec["license"], texts[0]["text"])
        for text, found in zip(spec["texts"], texts):
            if found and "license" in text:
                check_license(f"{spec['name']}'s {text['title']}", text["license"], found["text"])
            if found and "parts" in text:
                license_parts(found["text"], text["parts"], f"{spec['name']}'s {text['title']}")
        notices += [text for text in texts if text]
        listed.append(
            {
                "name": spec["name"],
                "version": spec["version"],
                "url": spec["url"],
                "license": spec["license"],
                "notices": notices,
            }
        )
    return listed


def mac_list(arguments, warnings):
    """The open-source code inside Reqly.app."""
    resolved = pins(RESOLVED)
    # The app resolves ReqlyKit's packages, at the same versions, and the ones it alone uses.
    app_resolved = pins(APP_RESOLVED)
    if any(app_resolved.get(key, {}).get("state") != pin["state"] for key, pin in resolved.items()):
        raise Problem("ReqlyKit and the Xcode project resolve different packages. Resolve both again.")
    packages = []
    for identity, pin in app_resolved.items():
        checkouts = arguments.checkouts if identity in resolved else arguments.app_checkouts
        packages.append(package(identity, pin, checkouts, warnings, "mac"))
    packages.append(quickjs())
    return packages


def windows_list(arguments, warnings):
    """The open-source code inside Reqly for Windows: ReqlyKit's, the C code Windows alone needs, its NuGet
    packages', and the runtimes it carries."""
    resolved = pins(RESOLVED)
    windows_resolved = pins(WINDOWS_RESOLVED)
    states = {key: pin["state"] for key, pin in resolved.items()}
    if {key: pin["state"] for key, pin in windows_resolved.items()} != states:
        raise Problem("ReqlyKit and windows/ReqlyCore resolve different packages. Resolve both again.")
    if {key: pin["state"] for key, pin in pins(CORE_INTERFACE_RESOLVED).items()} != states:
        raise Problem("ReqlyKit and core-interface resolve different packages. Resolve both again.")
    packages = [
        package(identity, pin, arguments.checkouts, warnings, "windows") for identity, pin in windows_resolved.items()
    ]
    windows_boringssl(next(package for package in packages if package["name"] == "swift-nio-ssl"))
    windows_patches(packages)
    packages += [quickjs(), zlib(), brotli(), sqlite()]
    packages += nuget_packages(warnings)
    packages += runtimes(RUNTIMES, warnings)
    return packages


def linux_list(arguments, warnings):
    """The open-source code inside Reqly for Linux: ReqlyKit's packages, QuickJS-ng, Brotli's decoder, and
    Swift's runtime, with ICU, linked into its program, with Swift's backtracer beside it."""
    states = {key: pin["state"] for key, pin in pins(RESOLVED).items()}
    linux_resolved = pins(LINUX_RESOLVED)
    if {key: pin["state"] for key, pin in linux_resolved.items()} != states:
        raise Problem("ReqlyKit and linux/ resolve different packages. Resolve both again.")
    packages = [
        package(identity, pin, arguments.checkouts, warnings, "linux") for identity, pin in linux_resolved.items()
    ]
    packages += [quickjs(), brotli()]
    # Every text of Linux's runtimes is on GitHub, as the packages' are on the web, so none may be missing.
    packages += runtimes(LINUX_RUNTIMES, warnings, required=True)
    return packages


# The libraries Reqly for Linux's program, and its backtracer, use from your system, which the package
# doesn't carry but depends on: each with its license by name, as its project gives it, and the files the
# programs need, as readelf says, with the loader for each architecture. linux/scripts/package.sh checks this
# names each file they need, and no other but the other architecture's loader. Your system has their
# licenses' texts: each package's copyright file, in /usr/share/doc, has its license's, or for the longer
# ones, such as the LGPL's, sends you to /usr/share/common-licenses, where they are. So the list and About
# name them in a section of their own, without them.
LGPL_2_1 = "GNU Lesser General Public License 2.1 or later"
LINUX_SYSTEM = {
    "title": "From your system",
    "about": "Reqly also uses these libraries from your system, which it doesn't carry. Each is under the"
    " license it names here. Your system has each license's text: the library's copyright file, in"
    " /usr/share/doc, has it, or says where it is, in /usr/share/common-licenses.",
    "libraries": [
        {
            "name": "cairo",
            "license": "GNU Lesser General Public License 2.1 or Mozilla Public License 1.1",
            "files": ["libcairo.so.2", "libcairo-gobject.so.2"],
        },
        {
            "name": "GCC's runtime libraries, libstdc++ and libgcc_s",
            "license": "GNU General Public License 3 or later, with the GCC Runtime Library Exception 3.1",
            "files": ["libstdc++.so.6", "libgcc_s.so.1"],
        },
        {"name": "GdkPixbuf", "license": LGPL_2_1, "files": ["libgdk_pixbuf-2.0.so.0"]},
        {
            "name": "GLib, with GObject and GIO",
            "license": LGPL_2_1,
            "files": ["libglib-2.0.so.0", "libgobject-2.0.so.0", "libgio-2.0.so.0"],
        },
        {
            "name": "The GNU C Library",
            "license": LGPL_2_1,
            "files": ["libc.so.6", "libm.so.6", "ld-linux-aarch64.so.1", "ld-linux-x86-64.so.2"],
        },
        {"name": "Graphene", "license": MIT, "files": ["libgraphene-1.0.so.0"]},
        {"name": "GTK 4", "license": LGPL_2_1, "files": ["libgtk-4.so.1"]},
        {"name": "GtkSourceView 5", "license": LGPL_2_1, "files": ["libgtksourceview-5.so.0"]},
        {"name": "HarfBuzz", "license": MIT, "files": ["libharfbuzz.so.0"]},
        {"name": "libadwaita", "license": LGPL_2_1, "files": ["libadwaita-1.so.0"]},
        {"name": "libsecret", "license": LGPL_2_1, "files": ["libsecret-1.so.0"]},
        {"name": "Pango", "license": LGPL_2_1, "files": ["libpango-1.0.so.0", "libpangocairo-1.0.so.0"]},
        {"name": "SQLite", "license": PUBLIC_DOMAIN, "files": ["libsqlite3.so.0"]},
        {"name": "The Vulkan loader", "license": APACHE, "files": ["libvulkan.so.1"]},
        {"name": "zlib", "license": "zlib License", "files": ["libz.so.1"]},
    ],
}


# Debian's short names for the licenses, as its machine-readable copyright format has them, or SPDX's
# where it has none. Swift's Runtime Library Exception is SPDX's Swift-exception.
DEP5_NAMES = {
    MIT: "Expat",
    APACHE: "Apache-2.0",
    APACHE_RLE: "Apache-2.0 with Swift exception",
    APACHE_LLVM: "Apache-2.0 with LLVM exception",
    BSD: "BSD-3-clause",
    BSD_2: "BSD-2-clause",
    GLADMAN: "Brian-Gladman-3-Clause",
    CC0: "CC0-1.0",
    UNICODE_V3: "Unicode-3.0",
    ICU_LICENSE: "ICU",
    NAIST: "NAIST-2003",
    PUBLIC_DOMAIN: "public-domain",
    # The licenses of BoringSSL's files.
    "isc": "ISC",
    "openssl": "OpenSSL",
    "apache": "Apache-2.0",
}
# What the copyright file's paths are for what isn't a package SwiftPM checks out: Reqly's own code, and
# Swift's toolchain, as swift:6.4.1-noble has it under /usr, with the backtracer where the package puts it.
DEP5_FILES = {
    "QuickJS-ng": "core/Sources/CQuickJS/*",
    "Brotli": "core/Sources/CBrotliBundled/*",
    "Swift": "usr/lib/swift_static/*",
    "ICU": "usr/lib/swift_static/linux/lib_FoundationICU.a",
}
# Swift's backtracer, as the toolchain has it and as the package installs it, in a paragraph after Swift's:
# it has Swift's standard library and runtime, with their code from LLVM, but none of Foundation, so none of
# the code swift-foundation's NOTICE.txt and uuid.c's notice are about.
DEP5_BACKTRACER = {
    "files": "usr/libexec/swift/linux/swift-backtrace-static usr/lib/reqly/swift-backtrace",
    "licenses": [APACHE_RLE, APACHE_LLVM],
}
# Where Swift's Runtime Library Exception starts, after the Apache License 2.0, and ends.
RUNTIME_EXCEPTION = (r"^As an exception, if you use this Software", r"4\(d\) of the License\.$")
# The licenses whose words a notice has after its copyright lines: where they start and end, so that
# the license's own paragraph has them, as well as the notice.
DEP5_LICENSE_CUTS = {
    "BSD-3-clause": (r"^Redistribution and use in source and binary forms", r"^DAMAGE\.$"),
    UUID_BSD: (r"^Redistribution and use in source and binary forms", r"^DAMAGE\.$"),
    "Brian-Gladman-3-Clause": (r"^LICENSE TERMS$", r"fitness for purpose\.$"),
}
# The notices whose text is a license paragraph of its own, so it's there once. LLVM's exceptions follow the
# Apache License 2.0 in theirs.
DEP5_LICENSE_NOTICES = {
    "BoringSSL's LICENSE": "OpenSSL",
    UNICODE["title"]: "Unicode-3.0",
    LLVM_EXCEPTIONS: DEP5_NAMES[APACHE_LLVM],
}
# The rule for Reqly's name and icon, in the words the Mac's and Windows' About have, as TRADEMARKS.md says.
TRADEMARK = "Reqly-trademark"
TRADEMARK_RULE = "The Reqly name, icon and wordmark aren't covered by the license."
TRADEMARK_TEXT = (
    f"{TRADEMARK_RULE} The Reqly Authors reserve them, so people can always tell the official Reqly apart from"
    " other versions. Reqly's TRADEMARKS.md says what you're welcome to do with them:"
    " https://github.com/parsamlm/reqly/blob/main/TRADEMARKS.md"
)
# The icons in the repository, and as the package installs them: the app's, at each size, and the
# notification area's glyph, net.reqly.Reqly-symbolic.svg.
DEP5_TRADEMARK_FILES = "design/logo/* linux/packaging/icons/* usr/share/icons/*/apps/net.reqly.Reqly*"
# The order of the licenses' own paragraphs, at the end.
DEP5_LICENSE_ORDER = [
    "Expat",
    "Apache-2.0",
    DEP5_NAMES[APACHE_RLE],
    DEP5_NAMES[APACHE_LLVM],
    "BSD-2-clause",
    "BSD-3-clause",
    UUID_BSD,
    "Brian-Gladman-3-Clause",
    "CC0-1.0",
    "ICU",
    "ISC",
    "NAIST-2003",
    "OpenSSL",
    "public-domain",
    "Unicode-3.0",
    TRADEMARK,
]


def prose(text):
    """Sentences of the script's own, wrapped as the file's other lines are."""
    return textwrap.fill(" ".join(text.split()), width=99)


def dep5_field(name, value):
    """A field, its first line after the name and the others indented, with "." for a blank line."""
    first, *rest = value.split("\n")
    return "\n".join([f"{name}: {first}".rstrip()] + [f" {line}" if line.strip() else " ." for line in rest])


def same_words(texts, what):
    """The one text that `texts` all have, compared by their words, or a Problem if they differ."""
    worded = {" ".join(text.split()): text for text in texts}
    if len(worded) != 1:
        raise Problem(f"The packages word {what} differently. Check them, then update the copyright writer.")
    return next(iter(worded.values()))


def license_file(spec):
    """The title of the notice that is a package's or a runtime's own license."""
    if "files" in spec:
        return spec["files"][0]
    if "texts" in spec:
        return spec["texts"][0]["title"]
    return "LICENSE"


def notice_parts(spec, notice):
    """The parts of a runtime's notice that holds other projects' licenses, with their specs, or None for a
    notice that isn't one."""
    text = next((text for text in spec.get("texts", []) if text["title"] == notice["title"]), {})
    if "parts" not in text:
        return None
    return license_parts(notice["text"], text["parts"], f"{spec['name']}'s {notice['title']}")


def license_of_notice(package, spec, notice):
    """The Debian names of the licenses a notice gives, or [] for one that gives none, such as a NOTICE. A
    notice that holds other projects' licenses gives those of its parts the runtime carries."""
    title, text = notice["title"], notice["text"]
    parts = notice_parts(spec, notice)
    if parts is not None:
        names = []
        for _, part in parts:
            names += [DEP5_NAMES[license] for license in part["licenses"] or [] if DEP5_NAMES[license] not in names]
        return names
    if title == license_file(spec):
        return [DEP5_NAMES[package["license"]]]
    texts = [text for text in spec.get("texts", []) if "license" in text]
    parts = spec.get("copied", []) + spec.get("missing", []) + texts
    part = next((part for part in parts if part["title"] == title), None)
    if part:
        return [part.get("dep5", DEP5_NAMES[part["license"]])]
    if title == "BoringSSL":
        return [DEP5_NAMES[kind] for kind, introduction in BORINGSSL_INTRODUCTIONS.items() if introduction in text]
    if title == "BoringSSL's LICENSE":
        return ["OpenSSL"]
    if title == "fiat-crypto's LICENSE":
        return ["Expat"] if "Permission is hereby granted, free of charge" in " ".join(text.split()) else ["Apache-2.0"]
    return []


def backtracer_paragraph(swift, holders):
    """The copyright file's paragraph for Swift's backtracer, which comes from the toolchain of `swift`, Swift's
    runtime, and is under its license and LLVM's alone."""
    names = " and ".join(DEP5_NAMES[license] for license in DEP5_BACKTRACER["licenses"])
    about = prose(
        f"Swift {swift['version']}'s backtracer, from {swift['url']}, as usr/lib/reqly/swift-backtrace, which"
        " writes a report when Reqly crashes. It has Swift's standard library and runtime, with their code from"
        " the LLVM project, but no Foundation, so none of the code that swift-foundation's NOTICE.txt and"
        " uuid.c's notice, in Swift's paragraph above, are about. Its licenses' texts are at the end."
    )
    return "\n".join(
        [
            f"Files: {DEP5_BACKTRACER['files']}",
            dep5_field("Copyright", "\n".join(holders)),
            f"License: {names}",
            dep5_field("Comment", about),
        ]
    )


def copyright_file(packages):
    """Reqly for Linux's copyright file, in Debian's machine-readable format: Reqly's code, its icon, each
    package and runtime in the list, and Swift's backtracer, with each license once at the end."""
    specs = dict(PACKAGES)
    specs.update({"quickjs-ng": {"copied": [UNICODE, ATOMICS]}, "brotli": {}})
    specs.update({runtime["name"].lower(): runtime for runtime in LINUX_RUNTIMES})
    reqly = tidy(read(REQLY_LICENSE)).split("\n")
    reqly_copyright = next(line for line in reqly if line.startswith("Copyright"))
    expat = tidy("\n".join(reqly[reqly.index(reqly_copyright) + 1 :]))
    check_license("Reqly", MIT, expat)

    licenses = {
        "Expat": [expat],
        "Apache-2.0": ["On Debian systems, the Apache License 2.0 is in /usr/share/common-licenses/Apache-2.0."],
        "CC0-1.0": ["On Debian systems, CC0 1.0 Universal is in /usr/share/common-licenses/CC0-1.0."],
        TRADEMARK: [prose(TRADEMARK_TEXT)],
    }
    paragraphs = [
        "\n".join(
            [
                "Format: https://www.debian.org/doc/packaging-manuals/copyright-format/1.0/",
                "Upstream-Name: Reqly",
                "Upstream-Contact: https://github.com/parsamlm/reqly/issues",
                "Source: https://github.com/parsamlm/reqly",
                dep5_field(
                    "Comment",
                    prose(
                        "Reqly for Linux is built from Reqly's repository, with the packages SwiftPM checks out"
                        " for it into linux/.build/checkouts, and with Swift's toolchain, whose runtime is linked"
                        " into usr/lib/reqly/reqly and whose backtracer is usr/lib/reqly/swift-backtrace. The"
                        " paths below are theirs, the toolchain's as Swift's images have it, under /usr, and the"
                        " package's own files' as they install. This file covers only what the package is built"
                        " from and installs: the repository's other folders, such as windows/third-party and"
                        " core/Sources/CZlibBundled, which Reqly for Linux doesn't build from, have licenses of"
                        " their own. usr/share/reqly/acknowledgements.json has the same licenses and notices,"
                        " and names the libraries Reqly uses from your system, which the package depends on but"
                        " doesn't carry, each with its own copyright file. This file is written by"
                        " tools/acknowledgements.py, and linux/scripts/package.sh checks the license it gives"
                        " each file the package installs."
                    ),
                ),
            ]
        ),
        "\n".join(
            [
                "Files: *",
                f"Copyright: {reqly_copyright}",
                "License: Expat",
                dep5_field("Comment", TRADEMARK_RULE),
            ]
        ),
        # Reqly's icon and wordmark, in the repository and as the package installs the icon.
        "\n".join(
            [
                f"Files: {DEP5_TRADEMARK_FILES}",
                f"Copyright: {reqly_copyright}",
                f"License: {TRADEMARK}",
            ]
        ),
    ]
    # The runtimes go last, in their own order: a file matches the last paragraph whose paths it's in, and
    # ICU is a file of Swift's toolchain.
    runtimes_order = [runtime["name"] for runtime in LINUX_RUNTIMES]

    def place(package):
        name = package["name"]
        return (runtimes_order.index(name) if name in runtimes_order else -1, name.lower())

    for package in sorted(packages, key=place):
        spec = specs[package["name"].lower()]
        names = [DEP5_NAMES[package["license"]]]
        holders = list(spec.get("holders", []))
        comments = []
        left_out = []
        for notice in package["notices"]:
            parts = notice_parts(spec, notice)
            for name in license_of_notice(package, spec, notice):
                if name not in names:
                    names.append(name)
                if name in DEP5_LICENSE_CUTS and notice["title"] != license_file(spec) and parts is None:
                    origin = f"{package['name']}'s {notice['title']}"
                    licenses.setdefault(name, []).append(cut(notice["text"], *DEP5_LICENSE_CUTS[name], origin))
            # Only the holders of the parts it carries, and a license's own text where a part has it.
            held = [piece for piece, part in parts if part["licenses"] is not None] if parts else [notice["text"]]
            for text in held:
                holders += [line for line in copyright_lines(text) if line not in holders]
            for piece, part in parts or []:
                if "text" in part:
                    license, start, end = part["text"]
                    origin = f"{package['name']}'s {notice['title']}"
                    text = textwrap.dedent(cut(piece, start, end, origin, part.get("plain", False)))
                    licenses.setdefault(DEP5_NAMES[license], []).append(text)
                if part["licenses"] is None:
                    left_out.append(part["left_out"])
            kept = DEP5_LICENSE_NOTICES.get(notice["title"])
            if kept:
                licenses.setdefault(kept, []).append(notice["text"])
            elif notice["title"] == license_file(spec) and package["license"] == APACHE:
                pass  # The Apache License 2.0 itself, which Debian has in common-licenses.
            elif notice["title"] == license_file(spec) and package["license"] == APACHE_RLE:
                # The same, with the exception after it.
                origin = f"{package['name']}'s {notice['title']}"
                exception = cut(notice["text"], *RUNTIME_EXCEPTION, origin)
                licenses.setdefault(DEP5_NAMES[APACHE_RLE], []).append(exception)
            else:
                comments.append(f"{notice['title']}:\n\n{notice['text']}")
            if notice["title"] == "BoringSSL" and BORINGSSL_INTRODUCTIONS["isc"] in notice["text"]:
                origin = f"{package['name']}'s BoringSSL notice"
                licenses.setdefault("ISC", []).append(cut(notice["text"], *BORINGSSL_LICENSES["isc"], origin))
        # A license and holders the file Reqly carries has besides its texts', as lib_FoundationICU.a has.
        also = spec.get("also", {})
        if also and DEP5_NAMES[also["license"]] not in names:
            names.append(DEP5_NAMES[also["license"]])
        holders += [line for line in also.get("holders", []) if line not in holders]
        if not holders:
            raise Problem(f"{package['name']}'s texts name no one who holds its copyright. Add its holders.")
        where = DEP5_FILES.get(package["name"], f"linux/.build/checkouts/{package['name']}/*")
        if package["name"] == "Swift":
            carried = (
                "linked into usr/lib/reqly/reqly, with its backtracer as usr/lib/reqly/swift-backtrace, which the"
                " next paragraph covers"
            )
        elif spec.get("linked", True):
            carried = "linked into usr/lib/reqly/reqly"
        else:
            carried = "resolved with SwiftNIO, but not linked into usr/lib/reqly/reqly"
        about = prose(f"{package['name']} {package['version']}, from {package['url']}, {carried}.")
        if "comment" in also:
            about += "\n\n" + prose(also["comment"])
        if left_out:
            code = ", ".join(left_out[:-1]) + " and " + left_out[-1] if len(left_out) > 1 else left_out[0]
            about += "\n\n" + prose(
                f"Its texts below also have the licenses of code that isn't in {package['name']} as Reqly carries"
                f" it: {code}."
            )
        paragraphs.append(
            "\n".join(
                [
                    f"Files: {where}",
                    dep5_field("Copyright", "\n".join(holders)),
                    f"License: {' and '.join(names)}",
                    dep5_field("Comment", "\n\n".join([about] + comments)),
                ]
            )
        )
        if package["name"] == "Swift":
            paragraphs.append(backtracer_paragraph(package, holders=spec["holders"]))

    used = set()
    for paragraph in paragraphs:
        for line in paragraph.split("\n"):
            if line.startswith("License: "):
                used.update(line[len("License: ") :].split(" and "))
    unknown = sorted((used - set(licenses)) | (used - set(DEP5_LICENSE_ORDER)))
    if unknown:
        raise Problem(f"The copyright file names {', '.join(unknown)}, which the writer has no text for. Add it.")
    for name in DEP5_LICENSE_ORDER:
        if name not in used:
            continue
        texts = licenses[name]
        if name == DEP5_NAMES[APACHE_RLE]:
            exception = same_words(texts, "the Runtime Library Exception")
            heading = "Runtime Library Exception to the Apache 2.0 License:"
            texts = [f"{licenses['Apache-2.0'][0]}\n\n{heading}\n\n{exception}"]
        elif name == DEP5_NAMES[APACHE_LLVM]:
            texts = [f"{licenses['Apache-2.0'][0]}\n\n{same_words(texts, 'the LLVM Exceptions')}"]
        paragraphs.append(dep5_field("License", f"{name}\n" + same_words(texts, f"the {name} license")))
    return "\n\n".join(paragraphs) + "\n"


def write_text(path, output, checking, what):
    """Writes `output` to `path`, or with `checking`, says whether the file already has it. True if it's up to
    date."""
    relative = os.path.relpath(path, ROOT)
    current = read(path) if os.path.exists(path) else None
    if checking:
        if current != output:
            print(f"error: {relative} is out of date. Run tools/acknowledgements.py.", file=sys.stderr)
            return False
        print(f"{relative} is up to date.")
    elif current != output:
        with open(path, "w", encoding="utf-8") as f:
            f.write(output)
        print(f"Wrote {relative}, with {what}.")
    else:
        print(f"{relative} was already up to date.")
    return True


def write(path, packages, checking):
    """Writes the list, or with `checking`, says whether the file already has it. True if it's up to date.
    Linux's list also has the libraries it uses from your system."""
    packages.sort(key=lambda package: package["name"].lower())
    contents = {"packages": packages}
    if path == LINUX_OUTPUT:
        contents["system"] = LINUX_SYSTEM
    output = json.dumps(contents, indent=2, ensure_ascii=False) + "\n"
    ok = write_text(path, output, checking, f"{len(packages)} packages")
    if path == LINUX_OUTPUT:
        ok = write_text(LINUX_COPYRIGHT, copyright_file(packages), checking, "the same packages") and ok
    return ok


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument(
        "--checkouts",
        default=os.path.join(ROOT, "core", ".build", "checkouts"),
        help="where SwiftPM checked the packages out (default: core/.build/checkouts)",
    )
    parser.add_argument(
        "--app-checkouts",
        default=newest_xcode_checkouts(),
        help="where Xcode checked out the packages only the app uses, such as Sparkle"
        " (default: the newest Reqly folder in Xcode's DerivedData)",
    )
    parser.add_argument(
        "--app",
        choices=["mac", "windows", "linux", "all"],
        default="all",
        help="which app's list to write (default: all)",
    )
    parser.add_argument("--check", action="store_true", help="only check that the files are up to date")
    arguments = parser.parse_args()

    warnings = []
    lists = []
    try:
        check_c_targets(linux=arguments.app in ("linux", "all"))
        if arguments.app in ("mac", "all"):
            lists.append((OUTPUT, mac_list(arguments, warnings)))
        if arguments.app in ("windows", "all"):
            lists.append((WINDOWS_OUTPUT, windows_list(arguments, warnings)))
        if arguments.app in ("linux", "all"):
            lists.append((LINUX_OUTPUT, linux_list(arguments, warnings)))
    except (Problem, OSError, subprocess.CalledProcessError) as error:
        sys.exit(f"error: {error}")
    # Only with every app's list is it clear that no package needs a text.
    if arguments.app == "all" and os.path.isdir(EXTRA_TEXTS):
        for filename in sorted(set(os.listdir(EXTRA_TEXTS)) - needed_texts):
            if not filename.startswith("."):
                warnings.append(f"No package needs tools/licenses/{filename} anymore, so it can go.")

    for warning in warnings:
        print(f"warning: {warning}", file=sys.stderr)
    try:
        if not all([write(path, packages, arguments.check) for path, packages in lists]):
            sys.exit(1)
    except Problem as error:
        sys.exit(f"error: {error}")


if __name__ == "__main__":
    main()
