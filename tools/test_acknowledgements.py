"""Tests of tools/acknowledgements.py's check of a package's sources for Linux's list, check_grants(), which
stops at a file with a license of its own or someone else's copyright, unless the list has it:

    python3 tools/test_acknowledgements.py
"""
import os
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


if __name__ == "__main__":
    unittest.main()
