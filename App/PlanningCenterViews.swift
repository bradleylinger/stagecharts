import SwiftUI
import PlanningCenterKit

/// Settings → Planning Center: sign in, choose what StageCharts does with plans, and which service types to show.
@available(iOS 18, macOS 14, *)
struct PlanningCenterSettingsSections: View {
    @EnvironmentObject var auth: PlanningCenterAuth
    @EnvironmentObject var pco: PlanningCenterSync
    @AppStorage(PlanningCenterSync.importKey) private var importPlans = true
    @AppStorage(PlanningCenterSync.chartsKey) private var fetchCharts = true
    @AppStorage(PlanningCenterSync.syncKey) private var keepInSync = true
    @AppStorage(PlanningCenterSync.sendKey) private var sendChanges = false
    @State private var types: [PCOServiceType] = []
    @State private var typesError: String?
    @State private var signInError: String?
    @State private var signingIn = false
    @State private var pickingPlan = false

    var body: some View {
        Section {
            if auth.isSignedIn {
                LabeledContent("Signed in to", value: auth.organization ?? "Planning Center")
                Button("Sign out of Planning Center", role: .destructive) { auth.signOut() }
            } else if !auth.isConfigured {
                Text("Planning Center sign-in isn't set up in this build yet.").foregroundStyle(.secondary)
            } else {
                Button {
                    signingIn = true
                    Task {
                        do { try await auth.signIn(); signInError = nil; await pco.loadOrganization(); await loadTypes() }
                        catch { signInError = error.localizedDescription }
                        signingIn = false
                    }
                } label: {
                    HStack {
                        Label("Sign in with Planning Center", systemImage: "person.crop.circle.badge.checkmark")
                        if signingIn { Spacer(); ProgressView() }
                    }
                }
                .disabled(signingIn)
                if let signInError { Text(signInError).font(.footnote).foregroundStyle(.red) }
            }
        } header: {
            Text("Account")
        } footer: {
            Text("Uses your own Planning Center login; StageCharts sees Services (plans, songs and charts) only.")
        }

        if auth.isSignedIn {
            Section {
                Toggle("Import plans as set lists", isOn: $importPlans)
                Toggle("Bring in missing charts", isOn: $fetchCharts)
                Toggle("Keep sets in sync", isOn: $keepInSync)
                Toggle("Send changes back", isOn: $sendChanges)
            } header: {
                Text("What StageCharts does")
            } footer: {
                Text("""
                Import: adds “Import from Planning Center…” to the library menu. Missing charts: songs not in your \
                library come in from the arrangement's chord chart (transposable), else its PDF. Keep in sync: when \
                the app opens, sets for upcoming services pick up songs, order and keys changed in Planning Center. \
                Send back: when you change a song's key or the order of a set made from a plan, the plan is updated \
                too (your account needs Editor rights for that service type).
                """)
            }

            Section {
                if types.isEmpty, typesError == nil { ProgressView() }
                if let typesError { Text(typesError).font(.footnote).foregroundStyle(.red) }
                ForEach(types) { t in
                    Toggle(t.name, isOn: Binding(
                        get: { !pco.hiddenServiceTypes.contains(t.id) },
                        set: { on in var h = pco.hiddenServiceTypes; if on { h.remove(t.id) } else { h.insert(t.id) }; pco.hiddenServiceTypes = h }))
                }
            } header: {
                Text("Service types")
            } footer: {
                Text("Plans from these service types are offered for import.")
            }
            .task(id: auth.isSignedIn) { if auth.isSignedIn, types.isEmpty { await loadTypes() } }

            Section {
                if importPlans { Button("Import a plan…", systemImage: "calendar.badge.plus") { pickingPlan = true } }
                Button {
                    Task { await pco.syncAllNow() }
                } label: {
                    HStack {
                        Label("Sync now", systemImage: "arrow.triangle.2.circlepath")
                        if pco.busy { Spacer(); ProgressView() }
                    }
                }
                .disabled(pco.busy)
                if let s = pco.status { Text(s).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled) }
            }
            .sheet(isPresented: $pickingPlan) { PlanningCenterPlanPicker { _ in } }
        }
    }

    private func loadTypes() async {
        do { types = try await pco.serviceTypes(); typesError = nil } catch { typesError = error.localizedDescription }
    }
}

/// Upcoming plans to import as set lists.
@available(iOS 18, macOS 14, *)
struct PlanningCenterPlanPicker: View {
    var onImported: (UUID) -> Void
    @EnvironmentObject var pco: PlanningCenterSync
    @Environment(\.dismiss) private var dismiss

    private struct Group: Identifiable { var type: PCOServiceType; var plans: [PCOPlan]; var id: String { type.id } }
    @State private var groups: [Group]?
    @State private var error: String?
    @State private var importing: String?

    var body: some View {
        NavigationStack {
            List {
                if let error { Text(error).foregroundStyle(.red) }
                if let groups, groups.isEmpty { Text("No upcoming plans.").foregroundStyle(.secondary) }
                ForEach(groups ?? []) { g in
                    Section(g.type.name) {
                        ForEach(g.plans) { plan in row(plan, typeName: g.type.name) }
                    }
                }
            }
            .overlay { if groups == nil && error == nil { ProgressView() } }
            .navigationTitle("Planning Center")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .task { await load() }
            .refreshable { await load() }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 460)
        #endif
    }

    private func row(_ plan: PCOPlan, typeName: String) -> some View {
        Button {
            importing = plan.id
            Task {
                let id = await pco.importPlan(plan, serviceTypeName: typeName)
                importing = nil
                if let id { onImported(id); dismiss() }
            }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(plan.dates.isEmpty ? "No date" : plan.dates).foregroundStyle(.primary)
                    let detail = [plan.title, plan.seriesTitle].compactMap { $0?.isEmpty == false ? $0 : nil }
                        + (plan.itemsCount.map { ["\($0) items"] } ?? [])
                    if !detail.isEmpty { Text(detail.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                if importing == plan.id { ProgressView() }
                else if pco.linkedSet(plan) != nil { Label("Imported", systemImage: "checkmark.circle.fill").labelStyle(.iconOnly).foregroundStyle(.green) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(importing != nil)
    }

    private func load() async {
        do { groups = try await pco.upcomingPlans().map { Group(type: $0.type, plans: $0.plans) }; error = nil }
        catch { self.error = error.localizedDescription }
    }
}
