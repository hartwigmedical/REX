import SwiftUI
import Perception

/// A sheet's frame, the same for each: its title with any controls beside
/// it, what it holds, and a row of buttons at its foot, where the button that
/// closes it answers Escape and the one the sheet is for answers Return, as a
/// Mac's sheets do. Built by hand, four of six had no button for Escape and
/// stayed open on it.
struct SheetFrame<Header: View, Content: View, Footer: View, Actions: View>: View {
    let title: String
    let width: CGFloat
    let minimumHeight: CGFloat
    /// What the button that closes it says, Cancel, Done or Close, what it
    /// says on hover, and what it does.
    let close: String
    let closeHelp: String
    let onClose: () -> Void
    let header: Header
    let content: Content
    /// What sits at the left of the foot, such as the settings for a run again.
    let footer: Footer
    /// The buttons after the one that closes it, the one the sheet is for
    /// last, with `.keyboardShortcut(.defaultAction)`.
    let actions: Actions

    init(title: String, width: CGFloat = 520, minimumHeight: CGFloat = 0,
         close: String = "Done", closeHelp: String = "", onClose: @escaping () -> Void,
         @ViewBuilder header: () -> Header,
         @ViewBuilder content: () -> Content,
         @ViewBuilder footer: () -> Footer,
         @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.width = width
        self.minimumHeight = minimumHeight
        self.close = close
        self.closeHelp = closeHelp
        self.onClose = onClose
        self.header = header()
        self.content = content()
        self.footer = footer()
        self.actions = actions()
    }

    var body: some View { WithPerceptionTracking { tracked } }

    private var tracked: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title).font(.ui(size: 15, weight: .semibold)).foregroundStyle(Theme.swiftUIText)
                    .cutShort(.middle)
                Spacer(minLength: 12)
                header
            }
            Divider()
            content
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                footer
                Spacer(minLength: 0)
                Button(close, action: onClose).keyboardShortcut(.cancelAction).help(closeHelp)
                actions
            }
        }
        .padding(20)
        .frame(minWidth: width * Theme.uiScale, idealWidth: width * Theme.uiScale,
               maxWidth: width * Theme.uiScale, minHeight: minimumHeight * Theme.uiScale,
               alignment: .topLeading)
        // Every word a sheet shows selects and copies, as a panel's does.
        .textSelection(.enabled)
        .background(Color(nsColor: Theme.background))
    }
}

extension SheetFrame where Actions == EmptyView {
    /// A sheet of results, run from its header and foot, closed by Done.
    init(title: String, width: CGFloat = 760, minimumHeight: CGFloat = 0,
         close: String = "Done", onClose: @escaping () -> Void,
         @ViewBuilder header: () -> Header,
         @ViewBuilder content: () -> Content,
         @ViewBuilder footer: () -> Footer) {
        self.init(title: title, width: width, minimumHeight: minimumHeight, close: close, onClose: onClose,
                  header: header, content: content, footer: footer, actions: { EmptyView() })
    }
}

extension SheetFrame where Header == EmptyView, Footer == EmptyView {
    /// A sheet that asks something, closed by Cancel or by what it is for.
    init(title: String, width: CGFloat = 520, close: String = "Cancel", closeHelp: String = "",
         onClose: @escaping () -> Void,
         @ViewBuilder content: () -> Content,
         @ViewBuilder actions: () -> Actions) {
        self.init(title: title, width: width, close: close, closeHelp: closeHelp, onClose: onClose,
                  header: { EmptyView() }, content: content, footer: { EmptyView() }, actions: actions)
    }
}
