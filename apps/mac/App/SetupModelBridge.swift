// The model steps of the guided setup (docs/specs/setup.md R21, R22): each step of `shared/config/model-steps-mac.json`
// asks for its set's work, and finishes or fails when that work reports, only once the step has started.
import Foundation
import DeliaCore
import DeliaNotes

/// What a failed model step says for its set's fixed failure code: one plain sentence with one action, never the code.
func modelFailure(_ code:String)->String {
    switch code {
    case "model-unavailable":S.setupFailModelMissing()
    case "model-load-failed":S.setupFailModelOpen()
    default:S.setupFailModelDownload() // model-load-or-download, and any code added later
    }
}
/// One model step: its id, its set, and whether it is the set's first load (else its verified download).
struct ModelStep:Decodable,Sendable {let id:String,set:String,load:Bool}
@MainActor final class SetupModelBridge {
    private let availability:@MainActor (String,ModelState)->Void
    private let steps:[ModelStep],request:@MainActor (String)->Void,event:@MainActor (SetupEvent)->Void
    private var latest:[String:(Int,ModelState)]=[:],running:Set<String>=[]
    init(steps:[ModelStep],request:@escaping @MainActor (String)->Void,event:@escaping @MainActor (SetupEvent)->Void,availability:@escaping @MainActor (String,ModelState)->Void = {_,_ in}) {
        self.steps=steps;self.request=request;self.event=event;self.availability=availability
    }
    /// Starts a model step: a failure reported before this start is not replayed, and a result that came first is.
    func start(_ id:String)->Bool {
        guard let step=steps.first(where:{$0.id==id}) else{return false}
        if case .failed = latest[step.set]?.1 {latest.removeValue(forKey:step.set)}
        running.insert(id);request(step.set);flush(step.set);return true
    }
    /// A set's state from its work; an older generation than the last one reported changes nothing.
    func changed(_ set:String,generation:Int,state:ModelState) {
        guard generation >= (latest[set]?.0 ?? -1) else{return}
        latest[set]=(generation,state);availability(set,state);flush(set)
    }
    private func flush(_ set:String) {
        guard let (_,state)=latest[set] else{return}
        for step in steps where step.set==set && running.contains(step.id) {
            let result:SetupEvent?
            switch state {
            case .ready:result = .finished(step.id)
            case .loading where !step.load:result = .finished(step.id)
            case .failed(let code):result = .failed(step.id,modelFailure(code))
            default:result=nil
            }
            if let result {running.remove(step.id);event(result)}
        }
    }
}
