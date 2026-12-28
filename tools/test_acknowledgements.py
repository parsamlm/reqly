"""Tests of tools/acknowledgements.py: its check of a package's sources for Linux's list, check_grants(), which
stops at a file with a license of its own or someone else's copyright, unless the list has it; how it finds
the licenses of the parts of Swift's and ICU's texts for Linux's copyright file, and what that file says of ICU
and the BSD licenses; which app has which copied code; and the libraries Linux's list names from your system:

    python3 tools/test_acknowledgements.py
"""
import itertools
import os
import re
import shutil
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import acknowledgements  # noqa: E402

APPLE = (
    "//===----------------------------------------------------------------------===//\n"
    "//\n"
    "// This source file is part of the SwiftASN1 open source project\n"
    "//\n"
    "// Copyright (c) 2019-2025 Apple Inc. and the SwiftASN1 project authors\n"
    "// Licensed under Apache License v2.0\n"
    "//\n"
    "// See LICENSE.txt for license information\n"
    "//\n"
    "// SPDX-License-Identifier: Apache-2.0\n"
    "//\n"
    "//===----------------------------------------------------------------------===//\n"
)


class CheckGrantsTests(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.folder)

    def write(self, path, text):
        full = os.path.join(self.folder, path)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "w", encoding="utf-8") as f:
            f.write(text)

    def check(self, spec=None):
        acknowledgements.check_grants("swift-planted", self.folder, spec or {"license": acknowledgements.APACHE})

    def test_stops_at_a_license_of_its_own(self):
        """Each way a file may give a license other than its package's, or hold someone else's copyright."""
        headers = [
            "// Permission is hereby granted, free of charge, to any person obtaining a copy",
            "// Redistribution and use in source and binary forms, with or without",
            "// Permission to use, copy, modify, and/or distribute this software for any",
            "// Permission is granted to anyone to use this software for any purpose,",
            "// To the extent possible under law, the authors have waived all copyright",
            "// ---- LLVM Exceptions to the Apache 2.0 License ----",
            "// The author has placed this file in the public domain.",
            "// This code is in the public domain.",
            "// The author disclaims copyright to this source code.",
            "// SPDX-License-Identifier: MIT",
            "// SPDX-License-Identifier: BSD-3-Clause */",
            "// LICENSE: MIT",
            "// License: ISC",
            "// Licensed under the MIT License.",
            "// Use of this source code is governed by a BSD-style license that can be\n// found in the LICENSE file.",
            "// it under the terms of the GNU General Public License as published by",
            "// it under the terms of the GNU Lesser General Public License as published by",
            "// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0.",
            "// Distributed under the Boost Software License, Version 1.0.",
            "// This work is licensed under a Creative Commons Attribution 4.0 License.",
            "// Available under the zlib license.",
            "// Copyright (c) 2019 Someone Else",
            "// Copyright 2019, Someone Else. All rights reserved.",
            "// Copyright © 2005-2020 Someone Else, et al.",
        ]
        for header in headers:
            with self.subTest(header):
                self.write("Sources/Planted/Planted.swift", f"{header}\n\nlet x = 1\n")
                with self.assertRaises(acknowledgements.Problem):
                    self.check()

    def test_passes_its_packages_own_files(self):
        """Apple's headers, under the Apache License 2.0, and words that only mention a license or the public
        domain, pass."""
        texts = [
            APPLE,
            APPLE.replace("Apache License v2.0", "Apache License v2.0 with Runtime Library Exception").replace(
                "Apache-2.0", "Apache-2.0 WITH Swift-exception"
            ),
            "// Copyright (c) 2021 - 2023 Apple Inc. and the Swift System project authors\n",
            "// Copyright (c) YEARS Apple Inc. and the SwiftNIO project authors\n",
            "/// Checks the certificate against the public domain name the client asked for.\n",
            "/// The above copyright notice is kept in the LICENSE file.\n",
            'func license(for name: String) -> String { "license: \\(name)" }\n',
            "// Licensed under the Apache License, Version 2.0 (the \"License\");\n",
        ]
        for text in texts:
            with self.subTest(text):
                self.write("Sources/Planted/Planted.swift", text + "\nlet x = 1\n")
                self.check()

    def test_passes_what_the_list_has(self):
        """A copied part, a missing text's file, a checked file, an unlinked folder, a package's own license by
        its SPDX tag, and its own authors."""
        mit = "// Permission is hereby granted, free of charge, to any person obtaining a copy\n"
        self.write("Sources/Copied/Copied.swift", mit)
        self.write("Sources/Missing/missing.h", "// LICENSE: MIT\n")
        self.write("Sources/Checked/Checked.swift", "// Licensed under the MIT License, as its tests are.\n")
        self.write("Sources/Unlinked/Unlinked.c", mit)
        spec = {
            "license": acknowledgements.APACHE,
            "copied": [{"title": "Copied", "file": "Sources/Copied/Copied.swift"}],
            "missing": [{"title": "Missing", "file": "missing.txt", "covers": "Sources/Missing/missing.h"}],
            "checked": {"Sources/Checked/Checked.swift": "it only mentions its tests' license"},
            "unlinked": ["Sources/Unlinked"],
        }
        self.check(spec)
        self.write("Sources/Own/Own.swift", "// Copyright 2024, gRPC Authors All rights reserved.\n")
        with self.assertRaises(acknowledgements.Problem):
            self.check(spec)
        self.check(dict(spec, authors=["gRPC Authors"]))
        self.write("Sources/Own/Own.swift", "// SPDX-License-Identifier: MIT\n")
        with self.assertRaises(acknowledgements.Problem):
            self.check(spec)
        self.check(dict(spec, license=acknowledgements.MIT))

    def test_looks_only_in_its_sources(self):
        """Only the package's `sources` folders, Sources unless it says, which its targets are in."""
        self.write("Tests/Planted/Planted.swift", "// SPDX-License-Identifier: MIT\n")
        self.check()
        self.write("GRDB/Planted.swift", "// SPDX-License-Identifier: GPL-2.0-only\n")
        self.check()
        with self.assertRaises(acknowledgements.Problem):
            self.check({"license": acknowledgements.MIT, "sources": ["GRDB", "Sources"]})


def runtime_text(runtime, title):
    """The text of one of a runtime's notices, as Linux's list has it."""
    spec = next(spec for spec in acknowledgements.LINUX_RUNTIMES if spec["name"] == runtime)
    text = next(text for text in spec["texts"] if text["title"] == title)
    return spec, text, acknowledgements.extra_text(runtime, dict(text, why=""), [], True)["text"]


class LicensePartsTests(unittest.TestCase):
    def names(self, runtime):
        """The Debian names of the licenses a runtime's notices give, in order, once each."""
        listed = acknowledgements.runtimes(acknowledgements.LINUX_RUNTIMES, [], True)
        package = next(spec for spec in listed if spec["name"] == runtime)
        spec = next(spec for spec in acknowledgements.LINUX_RUNTIMES if spec["name"] == runtime)
        names = []
        for notice in package["notices"]:
            names += [name for name in acknowledgements.license_of_notice(package, spec, notice) if name not in names]
        return names

    def test_names_every_license_of_swifts_and_icus_texts(self):
        """Each license in swift-foundation's NOTICE.txt and ICU's LICENSE, but those of code ICU's library
        hasn't."""
        self.assertEqual(
            self.names("Swift"),
            [
                "Apache-2.0 with Swift exception",
                "Apache-2.0",
                "BSD-2-clause",
                "Expat",
                "BSD-3-clause-uuid",
                "Apache-2.0 with LLVM exception",
            ],
        )
        self.assertEqual(
            self.names("ICU"), ["Unicode-3.0", "ICU", "BSD-3-clause", "NAIST-2003", "BSD-2-clause", "public-domain"]
        )

    def test_stops_at_a_part_it_doesnt_know(self):
        """A part no spec matches, such as one a new ICU adds, stops the script, as does one two match."""
        spec, text, words = runtime_text("ICU", "LICENSE")
        added = words + "\n" + "-" * 70 + "\n\nA New Library\n\nCopyright (c) 2026 Someone Else\n"
        with self.assertRaises(acknowledgements.Problem):
            acknowledgements.license_parts(added, text["parts"], "ICU's LICENSE")
        twice = text["parts"] + [{"part": r"^Google double-conversion$", "licenses": []}]
        with self.assertRaises(acknowledgements.Problem):
            acknowledgements.license_parts(words, twice, "ICU's LICENSE")

    def test_stops_at_a_part_without_its_licenses_words(self):
        """A part whose words are no longer those of a license its spec gives it."""
        spec, text, words = runtime_text("ICU", "LICENSE")
        acknowledgements.license_parts(words, text["parts"], "ICU's LICENSE")
        lao = words.index("Lao Word Break Dictionary Data")
        changed = words[:lao] + words[lao:].replace("Redistribution and use", "Use", 1)
        with self.assertRaises(acknowledgements.Problem):
            acknowledgements.license_parts(changed, text["parts"], "ICU's LICENSE")
        spec, text, words = runtime_text("Swift", "swift-foundation's NOTICE.txt")
        acknowledgements.license_parts(words, text["parts"], "swift-foundation's NOTICE.txt")
        with self.assertRaises(acknowledgements.Problem):
            acknowledgements.license_parts(
                words.replace("Permission is hereby granted", "Permission is given"), text["parts"], "NOTICE.txt"
            )

    def test_stops_at_a_part_thats_gone(self):
        """A spec no part matches, such as the time zones' once a new ICU drops them."""
        spec, text, words = runtime_text("ICU", "LICENSE")
        start = words.index("Time Zone Database")
        end = words.index("Google double-conversion")
        with self.assertRaises(acknowledgements.Problem):
            acknowledgements.license_parts(words[:start] + words[end:], text["parts"], "ICU's LICENSE")


class CopyrightFileTests(unittest.TestCase):
    """Linux's copyright file, as the writer makes it from the runtimes and QuickJS-ng, whose texts are in the
    repository, with the paragraphs found by their first lines."""

    @classmethod
    def setUpClass(cls):
        packages = acknowledgements.runtimes(acknowledgements.LINUX_RUNTIMES, [], True) + [acknowledgements.quickjs()]
        written = acknowledgements.copyright_file(packages)
        cls.paragraphs = {paragraph.split("\n")[0]: paragraph for paragraph in written.split("\n\n")}

    def field(self, paragraph, name):
        """A field's value, its lines after the first without the space they start with."""
        lines = self.paragraphs[paragraph].split("\n")
        first = next(i for i, line in enumerate(lines) if line.startswith(f"{name}: "))
        rest = [line[1:] for line in itertools.takewhile(lambda line: line.startswith(" "), lines[first + 1 :])]
        return "\n".join([lines[first][len(name) + 2 :]] + rest)

    def test_icus_paragraph_has_swift_foundation_icus_own_code(self):
        """lib_FoundationICU.a's paragraph, which a file matches rather than Swift's, names Swift's license and
        Apple, for the code swift-foundation-icu adds to ICU."""
        icu = "Files: usr/lib/swift_static/linux/lib_FoundationICU.a"
        self.assertIn("Apache-2.0 with Swift exception", self.field(icu, "License").split(" and "))
        self.assertIn("Apple Inc. and the Swift project authors", self.field(icu, "Copyright").split("\n"))
        self.assertIn("swift-foundation-icu's own code", " ".join(self.field(icu, "Comment").split()))

    def test_each_bsd_license_has_its_own_words(self):
        """BSD-3-clause, which ICU's parts are under, has the usual words, and uuid.c's own words have a name of
        their own, which only Swift's paragraph gives."""
        usual = " ".join(self.field("License: BSD-3-clause", "License").split())
        uuid = " ".join(self.field(f"License: {acknowledgements.UUID_BSD}", "License").split())
        self.assertIn("Neither the name of Google Inc. nor the names of its contributors", usual)
        self.assertNotIn("entire permission notice", usual)
        self.assertIn("the entire permission notice in its entirety", uuid)
        swift = next(line for line in self.paragraphs if line.startswith("Files: usr/lib/swift_static/*"))
        self.assertIn(acknowledgements.UUID_BSD, self.field(swift, "License").split(" and "))
        self.assertNotIn("BSD-3-clause", self.field(swift, "License").split(" and "))

    def license_of(self, path):
        """The license of the last paragraph whose Files `path` matches, as Debian's format and package.sh read
        them: * matches any characters, / too."""
        found = None
        for first in self.paragraphs:
            if first.startswith("Files: "):
                patterns = [re.escape(word).replace(r"\*", ".*") for word in first.split()[1:]]
                if any(re.fullmatch(pattern, path) for pattern in patterns):
                    found = self.field(first, "License")
        return found

    def test_the_backtracer_is_under_swifts_license_and_llvms_alone(self):
        """Swift's backtracer has Swift's standard library and runtime, with LLVM's code, but no Foundation, so
        none of the licenses of the code swift-foundation's NOTICE.txt and uuid.c's notice are about, which
        Swift's runtime, linked into the program, has."""
        backtracer = "Apache-2.0 with Swift exception and Apache-2.0 with LLVM exception"
        for path in ("usr/lib/reqly/swift-backtrace", "usr/libexec/swift/linux/swift-backtrace-static"):
            self.assertEqual(self.license_of(path), backtracer, path)
        runtime = self.license_of("usr/lib/swift_static/linux/libFoundationEssentials.a").split(" and ")
        self.assertIn(acknowledgements.UUID_BSD, runtime)
        self.assertIn("Expat", runtime)
        self.assertIn("Apache-2.0 with LLVM exception", runtime)


class AppsTests(unittest.TestCase):
    def test_xkcp_is_only_where_cryptokit_isnt(self):
        """swift-crypto's XKCP is in Windows' and Linux's lists, and nghttp2's table in all three."""
        crypto = acknowledgements.PACKAGES["swift-crypto"]
        http2 = acknowledgements.PACKAGES["swift-nio-http2"]
        self.assertNotIn(acknowledgements.XKCP, acknowledgements.copied_parts(crypto, "mac"))
        for app in ("windows", "linux"):
            self.assertEqual(
                acknowledgements.copied_parts(crypto, app), [acknowledgements.XKCP, acknowledgements.BRG_ENDIAN]
            )
        for app in acknowledgements.APPS:
            self.assertEqual(acknowledgements.copied_parts(http2, app), [acknowledgements.NGHTTP2])

    def test_windows_swift_has_the_same_texts_as_linuxs(self):
        """Windows' Swift runtime carries uuid.c and LLVM's code as Linux's does, each at its own version."""
        windows = next(spec for spec in acknowledgements.RUNTIMES if spec["name"] == "Swift")
        linux = next(spec for spec in acknowledgements.LINUX_RUNTIMES if spec["name"] == "Swift")
        self.assertEqual([text["title"] for text in windows["texts"]], [text["title"] for text in linux["texts"]])
        for text in windows["texts"]:
            self.assertIn(acknowledgements.WINDOWS_SWIFT, text["file"])


class SystemTests(unittest.TestCase):
    def test_names_each_library_once_with_its_license(self):
        """Each library has a name, a license and its files, and no file is named twice."""
        files = []
        for library in acknowledgements.LINUX_SYSTEM["libraries"]:
            with self.subTest(library.get("name")):
                self.assertTrue(library["name"] and library["license"] and library["files"])
                files += library["files"]
        self.assertEqual(len(files), len(set(files)))
        names = [library["name"].lower() for library in acknowledgements.LINUX_SYSTEM["libraries"]]
        self.assertEqual(names, sorted(names, key=lambda name: name.removeprefix("the ")))

    def test_says_where_the_licenses_texts_are(self):
        """Most of the libraries' copyright files, such as GTK's, have no text of the LGPL, but send you to
        /usr/share/common-licenses, so the section's words name it beside /usr/share/doc."""
        about = " ".join(acknowledgements.LINUX_SYSTEM["about"].split())
        for folder in ("/usr/share/doc", "/usr/share/common-licenses"):
            self.assertIn(folder, about)


if __name__ == "__main__":
    unittest.main()
