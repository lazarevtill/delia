// Spec: docs/specs/summary.md
// The engines a summary can be written by on the Mac (R7, R9, R12, R13, R16): On this Mac, the default on a Mac with the memory
// for it, Apple's on-device model, the default on any other, then the seven of `shared/config/summary.json`; the one chosen, each server engine's address and AI saved before they are
// taken, its key in the Keychain only, and Check's one fixed line. The window learns whether a key is saved for the
// address shown, never the key.

import DeliaCore
import DeliaNet
import Foundation
import Observation

/// R8's POST: `postEngine` unless a test or a check launch holds it.
typealias EngineSend = @Sendable (URL, [String: String], Data, EngineLimits, Bool) async -> Result<(status: Int, body: Data), EngineSendError>

/// What Settings shows of an engine: its address and AI, where its requests go, the host its key belongs to, whether it
/// needs one and has one saved for that host, and whether it writes on this Mac.
struct EngineView: Equatable {
    let id, base, model, endpoint: String
    let host: String?
    let needsKey, keySaved, onDevice: Bool
    /// An AI server the user runs: not Apple's model, and not a service a person signs up to, which needs a key.
    var ownServer: Bool { !onDevice && !needsKey }
    /// A server on this Mac, reached directly at `localhost` or a loopback address (`writesOnThisMac`), which the pages name as
    /// such, never by its host; whether it needs a key plays no part (summary R25).
    var onThisMac: Bool { !onDevice && host.map { writesOnThisMac(host: $0) } == true }
}

/// The engine a run takes at the click (ruling 11): a model on this Mac, Apple's, or a server with its base taken again by R7.
enum EngineSnapshot: Sendable {
    case onDevice(any TextModel)
    case server(id: String, protocol: EngineProtocol, base: String, model: String, host: String, needsKey: Bool, maxRequestChars: Int)

    /// The engine's id and the AI's name a saved answer keeps (R10): the model's engine, `apple`, and none for a model on this Mac.
    var saved: (preset: String, model: String) {
        switch self {
        case .onDevice(let model): (model.engine, "")
        case .server(let id, _, _, let model, _, _, _): (id, model)
        }
    }
    var maxRequestChars: Int {
        switch self {
        case .onDevice(let model): model.maxRequestChars
        case .server(_, _, _, _, _, _, let chars): chars
        }
    }
    /// R25 on the Mac: whether it writes on this Mac itself, a model on this Mac or a server reached directly at `localhost` or a
    /// loopback address (`writesOnThisMac`).
    var onThisMac: Bool {
        switch self {
        case .onDevice: true
        case .server(_, _, _, _, let host, _, _): writesOnThisMac(host: host)
        }
    }
    /// Who a run with it asks, as its problem names them.
    var writer: RunWriter {
        switch self {
        case .onDevice(let model): RunWriter(engine: model.engine, onThisMac: false)
        case .server(let id, _, _, _, let host, _, _): RunWriter(engine: id, onThisMac: writesOnThisMac(host: host))
        }
    }
}

/// Who a run asked: the engine's id, and whether it is a server the user runs on this Mac.
struct RunWriter: Equatable, Sendable { let engine: String; let onThisMac: Bool }

@MainActor @Observable final class SummaryEngines {
    nonisolated static let apple = "apple"
    /// On this Mac, `onThisPc` of `shared/config/summary.json` (R29).
    nonisolated static let delia = "delia"
    /// What Save, Save key, Remove key or Check last ran into, in Delia's own words; empty otherwise.
    private(set) var message = ""
    /// What Save, Save key, Remove key or Check last ran into; nil otherwise.
    private(set) var problem: SummaryProblem?
    /// The engines whose latest Test or run went wrong on their address or AI, so Settings opens Advanced around them; one
    /// leaves once a Test or a run of its own works.
    private(set) var addressFailed: Set<String> = []
    /// The engine's own message with that failure, shown under it in Settings only.
    private(set) var detail: String?
    /// Test's answer: the engine's one word, which the page never shows; it says the engine is working.
    private(set) var answer: String?
    /// The switch can finish before or after a Test. Each action owns its own result.
    private(set) var switchFailed = false
    private var hasCheck = false
    /// A check keeps the engine fixed while it waits for a reply. The switch needs only the save lock.
    private(set) var saving = false
    private var checking = false
    var busy: Bool { saving || checking }
    /// Counts each switch of engine asked for, taken or not, so the page empties a key typed and not saved (R16).
    private(set) var switches = 0
    /// R26: the pause's generation: every change of Settings that took effect and every Test that got an answer.
    private(set) var moves = 0
    /// R24: the runs' generation: a choice, an address or AI saved, a key saved or removed, the switch.
    private(set) var stops = 0
    /// R25: the consent's generation: a choice, an address or AI saved, the switch; never a key, a Test's answer or a template.
    private(set) var consents = 0
    /// Told once for each change that moved `moves`, with whether it moved `stops` too, after the counts moved.
    @ObservationIgnored var moved: ((_ stops: Bool) -> Void)?
    @ObservationIgnored private var waiting: [(switchOnly: Bool, turn: CheckedContinuation<Void, Never>)] = []
    /// The host each engine's key was saved for, as last read; the key itself is never kept here.
    private var keyHosts: [String: String] = [:]
    @ObservationIgnored var send: EngineSend
    /// Apple's model.
    let model: any TextModel
    /// R29: On this Mac, and whether this Mac lists it, by its memory; none in a launch that has it not.
    let local: (model: any TextModel, listed: @MainActor () -> Bool)?
    /// Told each engine a choice took, after its save (R30: choosing On this Mac asks for its download).
    @ObservationIgnored var chose: (String) -> Void = { _ in }
    let config: SummaryConfig
    let limits: EngineLimits
    /// Apple Intelligence's pane in System Settings (`summary-mac.json`).
    let appleSettingsURL: String
    private let settings: AppSettings
    /// Where a save Check makes runs, so Quit waits for it.
    private let work: SettingsWork
    private let makeKeys: (String) -> WebhookKeys
    @ObservationIgnored private var keychains: [String: WebhookKeys] = [:]

    /// `keys` opens an engine's Keychain service by its id, once.
    init(settings: AppSettings, config: SummaryConfig, model: any TextModel, local: (model: any TextModel, listed: @MainActor () -> Bool)? = nil,
         limits: EngineLimits, appleSettingsURL: String, work: SettingsWork, keys: @escaping (String) -> WebhookKeys,
         send: @escaping EngineSend) {
        self.settings = settings; self.config = config; self.model = model; self.local = local; self.limits = limits; self.appleSettingsURL = appleSettingsURL
        self.work = work; makeKeys = keys; self.send = send
    }

    /// R12: the one chosen; nothing chosen is On this Mac on a Mac that lists it, and otherwise, as an id no config names and On
    /// this Mac on a Mac that does not list it, Apple's model.
    var chosen: EngineView { view(chosenID) }
    /// R29: On this Mac first on a Mac that lists it, then Apple's model, then the config's engines in its order.
    var list: [EngineView] { ((listsLocal ? [Self.delia] : []) + [Self.apple] + config.presets.map(\.id)).map(view) }
    private var chosenID: String {
        let id = settings.value.summaryEngine ?? Self.delia
        return preset(id) != nil || id == Self.delia && listsLocal ? id : Self.apple
    }
    private var listsLocal: Bool { local?.listed() == true }
    /// The model on this Mac engine `id` writes with: Apple's, On this Mac's, or none for a server.
    func onDevice(_ id: String) -> (any TextModel)? {
        id == Self.delia && listsLocal ? local?.model : preset(id) == nil ? model : nil
    }
    private func preset(_ id: String) -> SummaryConfig.Preset? { config.presets.first { $0.id == id } }
    /// Offer the provider's key only while the address shown still points at that provider.
    func keyPage(for engine: EngineView) -> URL? {
        guard let preset = preset(engine.id), let page = preset.keyPage, let host = engine.host,
              host == engineHost(preset.baseUrl), URL(string: engine.base)?.scheme?.lowercased() == "https" else { return nil }
        return URL(string: page)
    }
    func modelChoices(for engine: EngineView) -> [String] {
        guard let provider = preset(engine.id), let models = provider.modelChoices,
              let base = try? engineBase(engine.base).get(), provider.isProviderBase(base) else { return [] }
        return models
    }
    func suggestedModel(for engine: EngineView) -> String? {
        guard keyPage(for: engine) != nil, let provider = preset(engine.id) else { return nil }
        if provider.modelChoices != nil && modelChoices(for: engine).isEmpty { return nil }
        return provider.firstModel ?? provider.model
    }
    private func view(_ id: String) -> EngineView {
        let set = settings.value.summaryEngines[id], preset = preset(id)
        let model = whiteSpaceTrimmed(set?.model ?? preset?.model ?? "")
        return view(id, base: set?.baseUrl ?? preset?.baseUrl ?? "", model: model)
    }
    /// R16: engine `id` as it would be with the address and AI `base` and `model`, as the page shows them before they are
    /// saved: where its requests would go, and whether a key is saved for that address's host.
    func view(_ id: String, base: String, model: String) -> EngineView {
        guard let preset = preset(id) else {
            return EngineView(id: id == Self.delia && listsLocal ? id : Self.apple, base: "", model: "", endpoint: "", host: nil, needsKey: false,
                              keySaved: false, onDevice: true)
        }
        let host = engineHost(base)
        let endpoint = (try? engineBase(base).get()).map { address in
            let name = whiteSpaceTrimmed(model)
            let wire = preset.wireProtocol(base: address, model: name)
            return wireRequest(EngineRequest(system: "", user: ""), engine: wire, base: address, model: name, key: nil, config: config).url
        } ?? ""
        return EngineView(id: id, base: base, model: model, endpoint: endpoint, host: host, needsKey: preset.key == "required",
                          keySaved: host != nil && keyHosts[id] == host, onDevice: false)
    }

    /// Reads which host the chosen engine's key is for, off the main actor.
    func load() async { await readKeyHost(chosenID) }

    /// R25 on the Mac: whether the saved engine `view` names writes a ready note's summary by itself, by its entry and its
    /// saved address, never one typed: Apple's model unless turned off; a server with no usable saved address never.
    func auto(_ view: EngineView) -> Bool {
        let saved = self.view(view.id), choice = settings.value.autoChoice(saved.id)
        if saved.onDevice { return autoOn(onThisMac: true, host: nil, chosen: choice) }
        guard let host = saved.host else { return false }
        return autoOn(onThisMac: writesOnThisMac(host: host), host: host, chosen: choice)
    }
    /// R25: before a server has a usable address this is a preference for the first save.
    /// No address means no automatic send, regardless of what the switch says.
    func switchOn(_ view: EngineView) -> Bool {
        if !view.onDevice && view.host == nil { return settings.value.autoChoice(view.id)?.on != false }
        return auto(view)
    }
    /// Compare the saved engine shown on the page after waiting. Never take the address or model being typed.
    func setAuto(_ id: String, on: Bool, shown: EngineView? = nil) async -> Bool {
        await turn(switchOnly: true); defer { done() }
        if !hasCheck { clear() }
        let saved = view(id)
        if let shown, chosenID != id || shown.id != id || !shown.base.unicodeScalars.elementsEqual(saved.base.unicodeScalars)
            || !shown.model.unicodeScalars.elementsEqual(saved.model.unicodeScalars) {
            switchFailed = true; return false
        }
        let accepted = await saveEntry(id, AutoChoice(host: saved.host, on: on))
        switchFailed = !accepted
        return accepted
    }
    /// R26: a change of Settings outside the engines that took effect, a template or the default: the pause ends.
    func pauseMoved() { changes(stops: false, consent: false) }
    /// Saves engine `id`'s entry; a change counts as the switch.
    private func saveEntry(_ id: String, _ choice: AutoChoice) async -> Bool {
        var changed = false
        do { try await settings.update { let before = $0; $0.setAuto(id, choice); changed = $0 != before } }
        catch { appLog.error("settings-save-failed"); return false }
        if changed { changes(stops: true, consent: true) }
        return true
    }
    /// R25: the entry choosing engine `id` writes, its consent for the host of its saved address: none while its entry is off,
    /// or one this version cannot read, which counts as off, and none for a server with no usable saved address.
    private func consentEntry(_ id: String) -> AutoChoice? {
        if settings.value.autoChoice(id)?.on == false { return nil }
        let saved = view(id)
        guard saved.onDevice || saved.host != nil else { return nil }
        return AutoChoice(host: saved.host, on: true)
    }
    /// R25 on the Mac: who an engine elsewhere is sent calls to by itself, as Settings names it: its name while its saved
    /// address is at the config's own host for it, else that host.
    func autoTarget(_ id: String) -> String {
        let own = preset(id).flatMap { engineHost($0.baseUrl) }
        guard let host = view(id).host else { return engineName(id) }
        return own?.unicodeScalars.elementsEqual(host.unicodeScalars) == true ? engineName(id) : host
    }
    /// A change that took effect, counted and told at once, before the action awaits anything more, so a run it stops goes no
    /// further while a Keychain step, a save or Test's request is still out.
    private func changes(stops: Bool, consent: Bool) {
        moves += 1; if stops { self.stops += 1 }; if consent { consents += 1 }
        moved?(stops)
    }

    /// R12: the engine, saved before it is taken; one that cannot be saved changes nothing and says so. True once taken.
    @discardableResult func choose(_ id: String) async -> Bool {
        guard id == Self.apple || preset(id) != nil || id == Self.delia && listsLocal else { return false }
        switches += 1
        await turn(); defer { done() }
        clear()
        var changed = false
        let consent = consentEntry(id)
        let provider = preset(id)
        do {
            try await settings.update {
                let before = $0
                $0.summaryEngine = id
                // Older settings keep the model they had, even an empty one, until an explicit choice.
                if $0.summaryEngines[id] == nil, let provider, let first = provider.firstModel {
                    $0.summaryEngines[id] = EngineSetting(baseUrl: provider.baseUrl, model: first)
                }
                if let consent { $0.setAuto(id, consent) } // R25: choosing an engine is consent, in the same save
                changed = $0 != before
            }
        }
        catch { appLog.error("settings-save-failed"); message = S.captureChoiceNotSaved(); return false }
        if changed { changes(stops: true, consent: true) }
        chose(id)
        await readKeyHost(id)
        return true
    }
    /// R12, R16: engine `id`'s address and AI as typed, saved; true once saved or when nothing changed.
    func save(_ id: String, base: String, model: String) async -> Bool {
        await turn(); defer { done() }
        clear()
        return await edit(id, base: base, model: model)
    }
    /// R9, R16: the address and AI shown saved first, then the key typed, trimmed, for that address's host.
    func saveKey(_ id: String, _ typed: String, base: String, model: String) async -> Bool {
        await turn(); defer { done() }
        clear()
        guard !whiteSpaceTrimmed(base).isEmpty else { failed(.url(.invalid), id); return false }
        guard await edit(id, base: base, model: model) else { return false }
        return await storeKey(id, typed)
    }
    /// The address was saved in this turn. Never send a check using an older key if its replacement failed.
    private func storeKey(_ id: String, _ typed: String) async -> Bool {
        guard let host = view(id).host else { failed(.url(.invalid), id); return false }
        do { try await keychain(id) { try saveSummaryKey($0, typed, host: host) } }
        catch {
            // The delete went through: the old key is gone, as Remove key would have it.
            if case WebhookKeys.Failure.lost = error { keyHosts[id] = nil; changes(stops: true, consent: false) }
            failed(.keychain, id); return false
        }
        keyHosts[id] = whiteSpaceTrimmed(typed).isEmpty ? nil : host
        changes(stops: true, consent: false)
        return true
    }
    /// R9: engine `id`'s key goes; one that is not there is no error.
    func removeKey(_ id: String) async {
        await turn(); defer { done() }
        clear()
        do { try await keychain(id) { try $0.delete() } } catch { failed(.keychain, id); return }
        keyHosts[id] = nil
        changes(stops: true, consent: false)
    }
    /// R13: `check.system` and `check.user` to engine `id`, its address and AI shown saved first, a settings change Quit waits
    /// for; its one word, or why not. Quit does not wait for the request.
    /// Quit's wait starts at the click, before anything else runs, and ends once the save has ended.
    @discardableResult func check(_ id: String, base: String, model: String, key: String = "",
                                  keySaved: @escaping @MainActor () -> Void = {}) -> Task<Void, Never> {
        let (saved, saving) = AsyncStream.makeStream(of: Never.self)
        work.run { for await _ in saved {} }
        return Task {
            let ready = await prepareCheck(id, base: base, model: model, key: key, keySaved: keySaved)
            saving.finish()
            guard ready else { return }
            defer { checking = false; resumeNext() }
            await sendCheck(id)
        }
    }
    private func prepareCheck(_ id: String, base: String, model: String, key: String,
                              keySaved: @MainActor () -> Void) async -> Bool {
        await turn(); defer { done() }
        clear()
        if preset(id) != nil {
            guard !whiteSpaceTrimmed(base).isEmpty else { failed(.url(.invalid), id); return false }
            guard await edit(id, base: base, model: model) else { return false }
            if !whiteSpaceTrimmed(key).isEmpty {
                guard await storeKey(id, key) else { return false }
                keySaved()
            }
        }
        hasCheck = true
        checking = true
        return true
    }
    /// Check's request to engine `id`, after its save.
    private func sendCheck(_ id: String) async {
        let snapshot: EngineSnapshot
        switch self.snapshot(id) { case .success(let taken): snapshot = taken; case .failure(let problem): failed(problem, id); return }
        let key: String?
        switch await self.key(for: snapshot) { case .success(let found): key = found; case .failure(let problem): failed(problem, id); return }
        switch await ask(EngineRequest(system: config.check.system, user: config.check.user), snapshot, key: key, config: config, limits: limits, send: send) {
        case .success(let word): answer = word; noted(nil, by: id); changes(stops: false, consent: false)
        case .failure(let problem): failed(problem, id)
        }
    }

    /// Ruling 11: the engine chosen now, taken at the click, with its base taken again by R7, as `settings.json` can be
    /// edited by hand.
    func snapshot() -> Result<EngineSnapshot, SummaryProblem> { snapshot(chosenID) }
    private func snapshot(_ id: String) -> Result<EngineSnapshot, SummaryProblem> {
        guard let preset = preset(id) else { return .success(.onDevice(onDevice(id) ?? model)) }
        let shown = view(id)
        switch engineBase(shown.base) {
        case .failure(let error): return .failure(.url(error))
        case .success(let base):
            guard let host = engineHost(base) else { return .failure(.url(.invalid)) }
            let wire = preset.wireProtocol(base: base, model: shown.model)
            return .success(.server(id: id, protocol: wire, base: base, model: shown.model, host: host,
                                    needsKey: preset.key == "required", maxRequestChars: preset.maxRequestChars))
        }
    }
    /// R12: the key a request to `snapshot` sends: the one saved for its host; none saved for it and one saved for another
    /// host is `keyHost`, and none at all is `noKey` for an engine that needs one.
    func key(for snapshot: EngineSnapshot) async -> Result<String?, SummaryProblem> {
        guard case .server(let id, _, _, _, let host, let needsKey, _) = snapshot else { return .success(nil) }
        do {
            let (key, other) = try await keychain(id) { keys -> (String?, Bool) in
                if let key = try summaryKey(keys, host: host) { return (key, false) }
                return (nil, try keys.read() != nil)
            }
            if let key { return .success(key) }
            return other ? .failure(.keyHost) : needsKey ? .failure(.noKey) : .success(nil)
        } catch { return .failure(.keychain) }
    }

    /// R12: the address and AI typed for engine `id` saved, the address as R7 takes it; a change to another host removes
    /// the key first, and a key that cannot be removed refuses the change.
    private func edit(_ id: String, base: String, model: String) async -> Bool {
        let shown = view(id)
        guard preset(id) != nil, base != shown.base || model != shown.model else { return true }
        let edited: (base: String, dropKey: Bool)
        switch editedBase(before: shown.base, typed: base) {
        case .success(let taken): edited = taken
        case .failure(let error): failed(.url(error), id); return false
        }
        if edited.dropKey {
            do { try await keychain(id) { try $0.delete() } } catch { failed(.keychain, id); return false }
            keyHosts[id] = nil
            changes(stops: true, consent: false) // the key went, whatever the save does
        }
        var changed = false
        let host = engineHost(edited.base), off = settings.value.autoChoice(id).map { !$0.on } ?? false
        do {
            try await settings.update {
                let before = $0
                $0.summaryEngines[id] = EngineSetting(baseUrl: edited.base, model: whiteSpaceTrimmed(model))
                // R25: saving an address or AI that changed is consent for its host, unless the user turned it off.
                if $0.summaryEngines[id] != before.summaryEngines[id], !off, host != nil { $0.setAuto(id, AutoChoice(host: host, on: true)) }
                changed = $0 != before
            }
        }
        catch { appLog.error("settings-save-failed"); message = S.captureChoiceNotSaved(); return false }
        if changed { changes(stops: true, consent: true) }
        return true
    }
    private func readKeyHost(_ id: String) async {
        guard preset(id) != nil, let host = try? await keychain(id, { try $0.read()?.host }) else { keyHosts[id] = nil; return }
        keyHosts[id] = host
    }
    private func clear() {
        message = ""; problem = nil; detail = nil; answer = nil
        hasCheck = false; switchFailed = false
    }
    /// A refusal of engine `id` in plain words, which name it; a key it lacks or did not accept is to be pasted here. The
    /// engine's own message comes with it when it gave one; the log gets its code alone.
    private func failed(_ problem: SummaryProblem, _ id: String) {
        appLog.error("summary-check-failed \(problem.code, privacy: .public)")
        let name = engineName(id)
        message = switch problem {
        case .engine(.unauthorized, _): S.summaryErrorUnauthorizedMac(name)
        case .noKey: S.summaryErrorNoKeySettingsMac(name)
        default: problem.words(id, onThisMac: view(id).onThisMac).text
        }
        self.problem = problem; noted(problem, by: id)
        if case .engine(_, let said) = problem { detail = said }
    }
    /// A Test's or a run's end by engine `id`: what went wrong, or nil when it worked.
    func noted(_ problem: SummaryProblem?, by id: String) {
        if problem?.aboutAddress == true { addressFailed.insert(id) } else { addressFailed.remove(id) }
    }
    private func turn(switchOnly: Bool = false) async {
        if !saving && (!checking || switchOnly) { saving = true; return }
        await withCheckedContinuation { waiting.append((switchOnly, $0)) }
    }
    private func done() { saving = false; resumeNext() }
    /// During the fixed-line request only consent can change. Saves remain serial, even if the reply arrives mid-save.
    private func resumeNext() {
        guard !saving, let next = waiting.firstIndex(where: { !checking || $0.switchOnly }) else { return }
        saving = true
        waiting.remove(at: next).turn.resume()
    }
    /// Engine `id`'s Keychain service, opened once.
    func keys(_ id: String) -> WebhookKeys {
        if let keys = keychains[id] { return keys }
        let keys = makeKeys(id); keychains[id] = keys
        return keys
    }
    /// The Keychain off the main actor, which it may hold.
    private func keychain<T: Sendable>(_ id: String, _ work: @escaping @Sendable (WebhookKeys) throws -> T) async throws -> T {
        let keys = keys(id)
        return try await Task.detached { try work(keys) }.value
    }
}

/// One request to the engine `snapshot` names, with `key`: the answer's text, or why there is none (R4 to R8). Apple's
/// model writes on this Mac; a server gets R4's or R5's POST, reached directly on this computer or the user's own network.
func ask(_ request: EngineRequest, _ snapshot: EngineSnapshot, key: String?, config: SummaryConfig, limits: EngineLimits,
         send: EngineSend) async -> Result<String, SummaryProblem> {
    switch snapshot {
    case .onDevice(let model):
        return await model.answer(system: request.system, user: request.user).mapError { .model($0) }
    case .server(_, let engine, let base, let model, let host, _, _):
        let wire = wireRequest(request, engine: engine, base: base, model: model, key: key, config: config)
        guard let url = URL(string: wire.url) else { return .failure(.url(.invalid)) }
        switch await send(url, wire.headers, wire.body, limits, isLocalHost(host)) {
        case .failure(let error): return .failure(.send(error))
        case .success(let answer):
            let answered = engineAnswer(status: answer.status, body: answer.body, engine: engine, key: key, detailChars: config.detailChars)
                .mapError { SummaryProblem.engine($0.failure, detail: $0.detail) }
            // R6, R9: an answer that holds the whole key is refused, never rewritten, so Check never shows it and no file keeps it.
            if case .success(let text) = answered, let key, !key.isEmpty, text.contains(key) { return .failure(.keyInAnswer) }
            return answered
        }
    }
}

/// An engine's name as Settings lists it.
func engineName(_ id: String) -> String {
    switch id {
    case SummaryEngines.apple: S.summaryEngineApple()
    case SummaryEngines.delia: S.summaryEngineDeliaMac()
    case "anthropic": S.summaryEngineAnthropic()
    case "openai": S.summaryEngineOpenai()
    case "litellm": S.summaryEngineLitellm()
    case "llamacpp": S.summaryEngineLlamacpp()
    case "ollama": S.summaryEngineOllama()
    case "lmstudio": S.summaryEngineLmstudio()
    case "responses": S.summaryEngineResponses()
    default: S.summaryEngineCustom()
    }
}
/// Where an engine's requests go, as a person knows it: a service by its name, a server the user runs by its address's host,
/// or by its name while it has none (summary R12, R16).
func engineTarget(_ engine: EngineView) -> String { engine.needsKey ? engineName(engine.id) : engine.host ?? engineName(engine.id) }
