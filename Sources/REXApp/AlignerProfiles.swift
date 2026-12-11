import SwiftUI
import Perception
import GBCore

/// The same profile and parameters at every place a realignment starts.
struct AlignerProfileControls: View {
    @Perception.Bindable var model: BrowserModel

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        Picker("Profile", selection: $model.realignProfileSelection) {
            ForEach(Realigner.Tool.allCases) { tool in
                Text("\(tool.rawValue) settings").tag("default:" + tool.rawValue)
            }
            ForEach(model.preferences.aligners.profiles) { profile in
                Text(profile.name).tag(profile.id.uuidString)
            }
        }
        .uiControlSize(.small).pickerLabel("Profile")
        TextField("Parameters", text: Binding(
            get: { model.preferences.aligners.extra(for: model.realignTool) },
            set: { model.preferences.aligners.setExtra($0, for: model.realignTool) }))
            .textFieldStyle(.roundedBorder).font(.ui(size: 10, design: .monospaced))
            .help("Additional aligner arguments, applied after the reporting options")
        if let profile = model.preferences.aligners.activeProfile {
            Picker("Aligner", selection: $model.realignTool) {
                ForEach(Realigner.Tool.allCases) { Text($0.rawValue).tag($0) }
            }
            .uiControlSize(.small).pickerLabel("Aligner")
            TextField("Profile name", text: Binding(
                get: { model.preferences.aligners.profiles.first { $0.id == profile.id }?.name ?? "" },
                set: { name in
                    if let index = model.preferences.aligners.profiles.firstIndex(where: { $0.id == profile.id }) {
                        model.preferences.aligners.profiles[index].name = name
                    }
                }))
                .textFieldStyle(.roundedBorder).font(.ui(size: 10))
            Button("Delete Profile") {
                model.preferences.aligners.selectedProfileID = nil
                model.preferences.aligners.profiles.removeAll { $0.id == profile.id }
            }
            .uiControlSize(.small)
        }
        Button("Save as New Profile") { model.saveAlignerProfile() }.uiControlSize(.small)
        Text("For the Realign panel alone. The Read pane's BWA, BWA + TARS and Realign card run the pipeline's "
             + "own command and index, under Pipeline indexes.")
            .panelNote(size: 9)
            .fixedSize(horizontal: false, vertical: true)
        ReportingControls(model: model)
    }
}
