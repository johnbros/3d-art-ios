import Foundation
import Testing

@testable import ArtCore

@Suite struct ShelfTests {
    private let root = temporaryFolder()
    private func shelf(now: Date = .now) -> PieceShelf { PieceShelf(root: root, now: now) }

    @discardableResult
    private func add(_ s: PieceShelf, in folder: UUID? = nil, isScene: Bool = false) -> UUID {
        let id = s.addPiece(in: folder, isScene: isScene)
        try! Data("{}".utf8).write(to: s.place(of: id).appendingPathComponent("index.json"))
        s.reload()
        return id
    }

    @Test func piecesNeedNoProject() {
        let s = shelf()
        let a = add(s), b = add(s, isScene: true)
        #expect(Set(s.pieces(in: nil).map(\.title)) == ["Piece 1", "Scene 1"])
        #expect(s.piece(a)?.isScene == false && s.piece(b)?.isScene == true && s.projects.isEmpty)
    }

    @Test func projectsAndFoldersSurviveReopening() {
        let s = shelf()
        let game = s.addFolder("  Forest "), people = s.addFolder("Characters", in: game)
        let id = add(s, in: people)
        s.rename(piece: id, to: "Knight")
        s.rename(piece: id, to: "   ")
        let again = shelf()
        #expect(again.projects.map(\.name) == ["Forest"])
        #expect(again.folders(in: game).map(\.name) == ["Characters"])
        #expect(again.pieces(in: people).map(\.title) == ["Knight"] && again.pieces(in: nil).isEmpty)
        #expect(again.path(to: people).map(\.name) == ["Forest", "Characters"])
        #expect(again.allPieces(in: game).count == 1)
    }

    @Test func somethingFromElsewhereGoesWhereItIsPut() {
        let s = shelf(), game = s.addFolder("Game"), props = s.addFolder("Props", in: game)
        let hat = UUID(), lost = UUID()
        s.addPiece(hat, title: "Hat", in: props)
        // A folder that went away meanwhile is no reason to lose the piece.
        s.addPiece(lost, title: "Lost", in: UUID())
        for id in [hat, lost] { try? Data("x".utf8).write(to: s.place(of: id).appendingPathComponent("index.json")) }
        let again = shelf()
        #expect(again.piece(hat)?.folder == props)
        #expect(again.piece(lost) != nil && again.piece(lost)?.folder == nil)
    }

    @Test func movingKeepsIDsAndRefusesLoops() {
        let s = shelf()
        let a = s.addFolder("A"), b = s.addFolder("B", in: a), c = s.addFolder("C", in: b)
        let id = add(s, in: c)
        s.move(folder: a, to: c)
        s.move(folder: a, to: a)
        #expect(s.folder(a)?.parent == nil)
        s.move(folder: c, to: nil)
        #expect(s.projects.map(\.name) == ["A", "C"])
        s.move(piece: id, to: b)
        #expect(s.pieces(in: b).map(\.id) == [id])
        s.move(piece: id, to: nil)
        #expect(s.pieces(in: nil).map(\.id) == [id])
    }

    @Test func deletingAProjectCanBeTakenBackPieceByPiece() {
        let s = shelf()
        let game = s.addFolder("Game"), props = s.addFolder("Props", in: game)
        let sword = add(s, in: props), hero = add(s, in: game), other = add(s)
        s.delete(folder: game)
        #expect(s.projects.isEmpty && s.pieces.map(\.id) == [other])
        #expect(Set(s.deletedPieces.map(\.id)) == [sword, hero])
        let again = shelf()
        again.restore(piece: sword)
        #expect(again.path(to: props).map(\.name) == ["Game", "Props"])
        #expect(again.pieces(in: props).map(\.id) == [sword] && again.deletedPieces.map(\.id) == [hero])
    }

    @Test func deletedPiecesAreKeptForAMonth() {
        let s = shelf()
        let game = s.addFolder("Game"), id = add(s, in: game)
        s.delete(folder: game)
        #expect(shelf(now: .now.addingTimeInterval(29 * 24 * 3600)).deletedPieces.count == 1)
        let later = shelf(now: .now.addingTimeInterval(31 * 24 * 3600))
        #expect(later.deletedPieces.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: later.place(of: id).path))
    }

    @Test func onlyDeletedPiecesCanBeErased() {
        let s = shelf(), id = add(s)
        s.erase(piece: id)
        #expect(s.pieces.count == 1)
        s.delete(piece: id)
        s.erase(piece: id)
        #expect(s.deletedPieces.isEmpty && !FileManager.default.fileExists(atPath: s.place(of: id).path))
    }

    @Test func losingTheProjectListLosesNoArt() throws {
        let s = shelf()
        let id = add(s, in: s.addFolder("Game"))
        try Data("garbage".utf8).write(to: root.appendingPathComponent("projects.json"))
        let again = shelf()
        #expect(again.pieces(in: nil).map(\.id) == [id])
        try Data("garbage".utf8).write(to: s.place(of: id).appendingPathComponent("info.json"))
        #expect(shelf().pieces.map(\.title) == ["Untitled"])
    }

    @Test func copiesGetTheirOwnNames() {
        let s = shelf(), id = add(s)
        s.copy(piece: id)
        s.copy(piece: id)
        #expect(Set(s.pieces.map(\.title)) == ["Piece 1", "Piece 1 copy", "Piece 1 copy 2"])
    }

    @Test func theOnlyPieceOfTheFirstVersionMovesIn() throws {
        let old = temporaryFolder()
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: old.appendingPathComponent("index.json"))
        let s = PieceShelf(root: root, oldPiece: old)
        #expect(s.pieces.map(\.title) == ["Piece 1"] && !FileManager.default.fileExists(atPath: old.path))
        #expect(PieceShelf(root: root, oldPiece: old).pieces.count == 1)
    }
}
