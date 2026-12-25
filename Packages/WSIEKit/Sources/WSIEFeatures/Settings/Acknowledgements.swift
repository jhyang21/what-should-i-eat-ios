import WSIEDesign

/// A notice the app must carry for something it ships.
struct Acknowledgement {
    let title: String
    /// For a Swift package: its name as its URL ends, without `.git`, and
    /// the version whose licence `notice` copies. Nil for anything else.
    let package: String?
    let version: String?
    let notice: String
}

/// Every notice, in the order Acknowledgements shows them.
/// `scripts/tests/test_notices.py` fails when a package in `Package.swift`
/// or `project.yml` has no entry, when an entry names a package the app no
/// longer links, or when the pinned version differs from `version`, so a
/// bump re-reads the licence.
enum Acknowledgements {
    /// Yelp's only while the app asks Yelp (design/DesignDoc.md, "With Yelp
    /// off in the build").
    static func shown(asksYelp: Bool) -> [Acknowledgement] {
        asksYelp ? always + [yelp] : always
    }

    private static let yelp =
        Acknowledgement(title: "Yelp", package: nil, version: nil, notice: WSIEYelpArt.acknowledgement)

    private static let always: [Acknowledgement] = [
        Acknowledgement(
            title: "Bricolage Grotesque",
            package: nil,
            version: nil,
            notice: "Copyright 2022 The Bricolage Grotesque Project Authors. "
                + "Licensed under the SIL Open Font License, Version 1.1."
        ),
        Acknowledgement(
            title: "GRDB",
            package: "GRDB.swift",
            version: "7.11.1",
            notice: """
            Copyright (C) 2015-2025 Gwendal Roué

            Permission is hereby granted, free of charge, to any person obtaining a copy of this \
            software and associated documentation files (the "Software"), to deal in the Software \
            without restriction, including without limitation the rights to use, copy, modify, \
            merge, publish, distribute, sublicense, and/or sell copies of the Software, and to \
            permit persons to whom the Software is furnished to do so, subject to the following \
            conditions:

            The above copyright notice and this permission notice shall be included in all copies \
            or substantial portions of the Software.

            THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, \
            INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A \
            PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT \
            HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF \
            CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE \
            OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
            """
        ),
    ]
}
