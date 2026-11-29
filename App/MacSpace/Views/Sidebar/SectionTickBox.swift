import MacSpaceCore
import SwiftUI

/// The checkbox at the foot of a suggestion section (#45), in the items' checkbox column: on when
/// every item is ticked, mixed when some are, off when none. A click does `action`, whatever the
/// checkbox would toggle to (`BulkTick`).
struct SectionTickBox: View {
    let state: BulkTick.State
    let action: BulkTick.Action
    let isEnabled: Bool
    let perform: () -> Void

    var body: some View {
        // A native mixed checkbox comes from several sources that disagree; only the first acts, so
        // one click performs once.
        Toggle(sources: sources, isOn: \.self) { EmptyView() }
            .toggleStyle(.checkbox)
            .labelsHidden()
            .disabled(!isEnabled)
            .frame(width: WindowLayout.rowSlot)
            .help(actionTitle)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Tutte le voci"))
            .accessibilityValue(stateTitle)
            .accessibilityAddTraits(.isToggle)
            // `.ignore` drops the checkbox's own press: VO-Space acts through the default action.
            .accessibilityAction { if isEnabled { perform() } }
            .accessibilityAction(named: actionTitle) { if isEnabled { perform() } }
    }

    private var sources: [Binding<Bool>] {
        let acting = Binding(get: { state != .none }, set: { _ in perform() })
        guard state == .some else { return [acting] }
        return [acting, .constant(false)]
    }

    private var stateTitle: Text {
        switch state {
        case .all: Text("Spuntate")
        case .some: Text("Alcune spuntate")
        case .none: Text("Non spuntate")
        }
    }

    private var actionTitle: Text {
        switch action {
        case .untickAll: Text("Togli tutte le spunte")
        case .restorePreselection: Text("Ripristina la preselezione")
        case .tickAll: Text("Spunta tutte")
        }
    }
}
