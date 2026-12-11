import Foundation
import Testing
import GBCore
@testable import REXApp

@Test func profilesKeepIndependentParametersAndSurviveSettingsReload() throws {
    var settings = AlignerSettings()
    settings.extraArguments[Realigner.Tool.bwa.rawValue] = "-k 17"
    var reporting = Realigner.Reporting()
    reporting.xaHitLimit = 91
    let profile = AlignerProfile(name: "Repeat reads", tool: .bwa, arguments: "-k 11", reporting: reporting)
    settings.profiles = [profile]
    settings.selectedProfileID = profile.id
    #expect(settings.extra(for: .bwa) == "-k 11")
    settings.setExtra("-k 13", for: .bwa)
    #expect(settings.extraArguments[Realigner.Tool.bwa.rawValue] == "-k 17")
    let restored = try JSONDecoder().decode(AlignerSettings.self, from: JSONEncoder().encode(settings))
    #expect(restored == settings)
    #expect(restored.activeProfile?.reporting.xaHitLimit == 91)
    settings.selectedProfileID = nil
    #expect(settings.extra(for: .bwa) == "-k 17")
}

@Test func oldAlignerSettingsKeepTheirParametersWithoutInventingAProfile() throws {
    let text = #"{"tool":"bwa","extraArguments":{"bwa":"-k 19"}}"#
    let settings = try JSONDecoder().decode(AlignerSettings.self, from: Data(text.utf8))
    #expect(settings.profiles.isEmpty)
    #expect(settings.activeProfile == nil)
    #expect(settings.extra(for: .bwa) == "-k 19")
}

@Test @MainActor func changingTheProfileAppliesToAllRealignmentCallers() {
    let model = BrowserModel(preferences: Preferences())
    model.realignTool = .bwa
    model.preferences.aligners.setExtra("-k 11", for: .bwa)
    model.saveAlignerProfile()
    let selection = model.realignProfileSelection
    #expect(model.realignTool == .bwa)
    model.preferences.aligners.setExtra("-k 13", for: .bwa)
    model.realignProfileSelection = "default:" + Realigner.Tool.minimap2.rawValue
    #expect(model.realignTool == .minimap2)
    model.realignProfileSelection = selection
    #expect(model.preferences.aligners.extra(for: model.realignTool) == "-k 13")
    #expect(model.realignTool == .bwa)
}

@Test @MainActor func referenceChoicesDoNotDependOnAnAlignerIndex() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fasta = folder.appendingPathComponent("reference.fa").path
    try ">a\nACGT\n".write(toFile: fasta, atomically: true, encoding: .utf8)
    try "a\t4\t3\t4\t5\n".write(toFile: fasta + ".fai", atomically: true, encoding: .utf8)
    let model = BrowserModel(preferences: Preferences())
    model.realignTool = .bwa
    model.addLibraryTarget(path: fasta)
    model.effectiveRealignReference = fasta
    #expect(model.realignableReferences.contains(fasta))
    #expect(model.effectiveRealignReference == fasta)
    model.realignTool = .minimap2
    model.addLibraryTarget(path: fasta)
    #expect(model.preferences.library.targets.count == 1)
    #expect(model.effectiveRealignReference == fasta)
}
