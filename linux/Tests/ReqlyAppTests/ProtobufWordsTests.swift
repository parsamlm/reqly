import BodyKit
import CoreInterface
import Foundation
import Testing

@testable import ReqlyApp

/// What Settings › Protobuf and a body's message type menu say, without a window.
@Suite struct ProtobufWordsTests {
    /// Each source's count, as the Mac's row says it.
    @Test func countsEachSourcesFiles() {
        let english = Locale(identifier: "en_US")
        func count(_ number: Int?) -> String {
            ProtobufWords.count(.init(path: "/p", isFolder: true, name: "p", count: number), locale: english)
        }
        #expect(count(nil) == "Missing")
        #expect(count(0) == "Missing")
        #expect(count(1) == "1 file")
        #expect(count(14) == "14 files")
        #expect(count(5000) == "5,000 files")
    }

    @Test func placesEachProblem() {
        #expect(
            ProtobufWords.place(of: ProtoFileProblem(file: "forecast.proto", line: 12, message: "x"))
                == "forecast.proto, line 12")
        #expect(ProtobufWords.place(of: ProtoFileProblem(file: "protos", line: 0, message: "x")) == "protos")
    }

    /// A path in your home folder starts with ~, as on the Mac.
    @Test func shortensPathsInYourHomeFolder() {
        #expect(ProtobufWords.shortPath("/home/parsa/protos/weather", home: "/home/parsa") == "~/protos/weather")
        #expect(ProtobufWords.shortPath("/home/parsa", home: "/home/parsa/") == "~")
        #expect(ProtobufWords.shortPath("/home/parsamlm/x", home: "/home/parsa") == "/home/parsamlm/x")
        #expect(ProtobufWords.shortPath("/srv/protos", home: "") == "/srv/protos")
        #expect(ProtobufWords.shortPath("/srv/protos", home: "/") == "/srv/protos")
    }

    /// The menu's button and tooltip, as the Mac's say them.
    @Test func namesTheTypeABodyIsReadAs() {
        #expect(ProtobufWords.button(readAs: nil) == "No Schema")
        #expect(ProtobufWords.button(readAs: "weatherly.v1.Forecast") == "Forecast")
        #expect(ProtobufWords.button(readAs: "Forecast") == "Forecast")
        #expect(ProtobufWords.tooltip(readAs: nil) == "Fields show by number. Choose a message type.")
        #expect(
            ProtobufWords.tooltip(readAs: "weatherly.v1.Forecast")
                == "Read as weatherly.v1.Forecast. Choose another message type.")
        #expect(
            ProtobufWords.hint(hasMessageTypes: true)
                == "Fields show by number. Choose the body's message type to see their names.")
        #expect(
            ProtobufWords.hint(hasMessageTypes: false)
                == "Fields show by number. Add the .proto files to see their names and types.")
    }

    /// Up to 24 types in the menu itself; past that, a submenu for each package, in order, with
    /// the types without one last, under "No Package".
    @Test func groupsManyTypesByPackage() {
        #expect(ProtobufWords.groups([]).isEmpty)
        let few = ["weatherly.v1.Day", "weatherly.v1.Forecast", "Ping"]
        let inline = ProtobufWords.groups(few)
        #expect(inline.count == 1 && inline[0].package == nil && inline[0].types == few)
        let exactly = (1...24).map { "a.T\($0)" }
        #expect(ProtobufWords.groups(exactly).map(\.package) == [nil])

        let many =
            (1...20).map { "weatherly.v1.T\($0)" } + ["Loose", "auth.Token", "weatherly.v2.Day", "Other", "auth.User"]
        let groups = ProtobufWords.groups(many)
        #expect(groups.map(\.package) == ["auth", "weatherly.v1", "weatherly.v2", "No Package"])
        #expect(groups[0].types == ["auth.Token", "auth.User"])
        #expect(groups[1].types.count == 20)
        #expect(groups[3].types == ["Loose", "Other"])
    }

    /// The Mac's words for the page.
    @Test func saysWhatThePageIsFor() {
        #expect(ProtobufWords.noFiles == "No .proto files yet. Without them, fields show by their numbers.")
        #expect(ProtobufWords.reloadTooltip == "Read the files again, after you change them")
        #expect(ProtobufWords.footer.hasSuffix("or when you click Reload."))
    }
}
