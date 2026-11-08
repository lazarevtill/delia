// The cheap live path on a meeting file (docs/development/hardware-tests.md, docs/specs/recording.md R34), as opt-in
// hardware tests: the file is fed in real time to the production live worker, the shared decoder pool and the
// selected Parakeet engine, loaded and warmed once, with the computer's sound the same file `liveShiftSeconds` later,
// and every publication is saved with `NoteStore.replaceLive`. The paired test decodes the same two timelines as the
// run after Stop does. Each writes one JSON result; energy is sampled outside the process.
import Foundation
import Testing
import Synchronization
import DeliaCore
import DeliaAudio
@testable import DeliaSpeech
import DeliaStore
@testable import DeliaNotes

private let environment=ProcessInfo.processInfo.environment
private let hardware=environment["DELIA_HW_TESTS"]=="1"
private let checkout=(0..<7).reduce(URL(filePath:#filePath)) {p,_ in p.deletingLastPathComponent()}
private func shared(_ name:String) throws->Data {try Data(contentsOf:checkout.appending(path:"shared/config/\(name)"))}

/// `DELIA_MODELS_DIR`, else `models/` in the data folder named by `shared/config/app.json`.
private func modelsDir() throws->URL {
    if let dir=environment["DELIA_MODELS_DIR"],!dir.isEmpty {return URL(filePath:dir,directoryHint:.isDirectory)}
    struct App:Decodable {let identifier:String}
    return try DataDir.system(identifier:JSONDecoder().decode(App.self,from:shared("app.json")).identifier).root.appending(path:"models",directoryHint:.isDirectory)
}
/// The process's user and system CPU seconds so far.
private func cpuSeconds()->Double {
    var usage=rusage();getrusage(RUSAGE_SELF,&usage)
    return Double(usage.ru_utime.tv_sec+usage.ru_stime.tv_sec)+Double(usage.ru_utime.tv_usec+usage.ru_stime.tv_usec)/1e6
}
/// Nearest-rank p50, p95 and the maximum, or nil for no values.
private func distribution(_ values:[Double])->[String:Double]? {
    guard let last=values.max() else {return nil}
    let sorted=values.sorted()
    func rank(_ p:Double)->Double {sorted[Int((Double(sorted.count)*p).rounded(.up))-1]}
    return ["count":Double(sorted.count),"p50":rank(0.5),"p95":rank(0.95),"max":last]
}
private func sha256(_ url:URL) throws->String {
    let process=Process();process.executableURL=URL(filePath:"/usr/bin/shasum");process.arguments=["-a","256",url.path]
    let pipe=Pipe();process.standardOutput=pipe;try process.run()
    let out=pipe.fileHandleForReading.readDataToEndOfFile()
    while process.isRunning {usleep(1000)}
    return String(decoding:out,as:UTF8.self).split(separator:" ").first.map(String.init) ?? ""
}
/// What the measurement needs from the settings: the engine, the live and transcript settings and the replay's own.
private struct Setup {
    let settings:TranscriptionSettings,config:SpeechConfig,manifest:ModelManifest,parameters:RunParameters
    let file:URL,output:URL,audio:[Float],shift:Int,tail:Int,feed:Int
    init() throws {
        settings=try JSONDecoder().decode(TranscriptionSettings.self,from:shared("transcription-mac.json"))
        config=try SpeechConfig(json:shared("speech.json")).withParakeet(version:settings.variant)
        manifest=try ModelManifest(json:shared("models-mac.json"))
        parameters=try settings.parameters(speechData:shared("speech.json"),manifestData:shared("models-mac.json"),me:"Me",person:{"Person \($0)"})
        guard let file=environment["DELIA_LIVE_FILE"],let output=environment["DELIA_LIVE_OUTPUT"] else {throw CocoaError(.fileNoSuchFile)}
        self.file=URL(filePath:file);self.output=URL(filePath:output);audio=try readWav(self.file)
        shift=samples(settings.measurement.liveShiftSeconds);tail=samples(settings.measurement.liveTailSeconds)
        feed=samples(Double(settings.measurement.liveFeedMs)/1000)
    }
    /// One source's timeline: the microphone is the file, the computer's sound the file `shift` later, both ending
    /// with `tail` of silence.
    func timeline(_ source:CaptureSource)->[Float] {
        let lead=source == .microphone ? 0:shift
        return [Float](repeating:0,count:lead)+audio+[Float](repeating:0,count:shift-lead+tail)
    }
    func pool(log:Calls)->DecoderPool {
        let config=config,manifest=manifest,dir=try? modelsDir()
        return DecoderPool(plans:[parameters.engineKey:config.chunkPlan(.parakeet)],factory:{_ in
            Logged(try ParakeetEngine.load(modelsDir:dir ?? URL(filePath:"/"),config:config,manifest:manifest),log:log)
        })
    }
    func write(_ result:[String:Any]) throws {
        try FileManager.default.createDirectory(at:output.deletingLastPathComponent(),withIntermediateDirectories:true)
        try JSONSerialization.data(withJSONObject:result,options:[.prettyPrinted,.sortedKeys]).write(to:output)
    }
}
/// Each decode of the engine: the source last read, its offset and length, when it started and ended, its words.
private final class Calls:Sendable {
    struct Call:Sendable {let source:CaptureSource,offset:Double,count:Int,start:Double,end:Double,words:Int}
    let list=Mutex([Call]()),source=Mutex(CaptureSource.microphone)
    let origin=ContinuousClock.now
    func now()->Double {let d=origin.duration(to:.now).components;return Double(d.seconds)+Double(d.attoseconds)/1e18}
}
private final class Logged:SpeechEngine,Sendable {
    let engine:ParakeetEngine,log:Calls
    init(_ engine:ParakeetEngine,log:Calls){self.engine=engine;self.log=log}
    var chunkPlan:ChunkPlan {engine.chunkPlan}
    func decode(_ audio:[Float],at offset:Double) async->[TimedWord]? {
        let start=log.now(),words=await engine.decode(audio,at:offset),end=log.now(),source=log.source.withLock{$0}
        log.list.withLock{$0.append(.init(source:source,offset:offset,count:audio.count,start:start,end:end,words:words?.count ?? -1))}
        return words
    }
}
/// A source's newest samples, as capture's live tail keeps them: at most `keep`, with the first one's index.
private final class Tail:Sendable {
    let state=Mutex((start:0,samples:[Float](),largest:0)),keep:Int
    init(keep:Int){self.keep=keep}
    func append(_ block:ArraySlice<Float>) {
        state.withLock {s in
            s.samples+=block
            if s.samples.count>keep {let drop=s.samples.count-keep;s.samples.removeFirst(drop);s.start+=drop}
            s.largest=max(s.largest,s.samples.count)
        }
    }
    var slice:TranscriptionSlice {state.withLock{TranscriptionSlice(start:$0.start,samples:$0.samples)}}
}

@Suite(.serialized) struct LiveReplayHardwareTests {
    // spec: recording R34
    @Test(.enabled(if:hardware),.timeLimit(.minutes(120))) func liveFileReplayLatency() async throws {
        let setup=try Setup(),live=setup.settings.live,log=Calls(),pool=setup.pool(log:log),key=setup.parameters.engineKey
        let timelines=Dictionary(uniqueKeysWithValues:CaptureSource.allCases.map{($0,setup.timeline($0))})
        let total=timelines[.microphone]!.count,tails=Dictionary(uniqueKeysWithValues:CaptureSource.allCases.map{($0,Tail(keep:samples(live.keepSeconds)))})
        // The note the publications are saved to, as while recording.
        let root=FileManager.default.temporaryDirectory.appending(path:"delia-live-\(UUID().uuidString)")
        defer {try? FileManager.default.removeItem(at:root)}
        let store=try NoteStore(dir:DataDir.at(root),headerLimit:1<<20),note=try await store.create(startMs:0,title:"replay",startLocal:"replay")
        _=try await store.beginCapture(note.header.id,generation:"replay")
        // Cold load and warm-up first, timed apart; a held lease keeps the engine for the worker.
        let processStart=cpuSeconds(),loadStart=log.now()
        let held=try await pool.acquire(key,priority:.userInitiated,live:true)
        let loaded=log.now()
        _=try await pool.decode(held,[Float](repeating:0.001,count:samples(live.minimumInputSeconds)),at:0,priority:.userInitiated)
        let warmed=log.now();log.list.withLock{$0.removeAll()}
        let firstSeen=Mutex([String:(source:CaptureSource,word:TimedWord,at:Double)]())
        let fed=Mutex(0),blanks=Mutex([CaptureSource:Int]()),gaps=Mutex([CaptureSource:Int]())
        // Each window as the worker closed it, and each publication once its save returned, with their times.
        let closed=Mutex([(source:CaptureSource,window:LiveDecision,at:Double)]()),published=Mutex([(source:CaptureSource,at:Double)]())
        let sequence=Mutex(0),progress=LiveProgress(),origin=log.origin
        let clock=LiveClock(now:{log.now()},sleepUntil:{try await ContinuousClock().sleep(until:origin.advanced(by:.seconds($0)))})
        let inputs=LiveInputs(read:{source in
            log.source.withLock{$0=source}
            return tails[source]!.slice
        },current:{fed.withLock{$0}<total},publish:{source,lines in
            let n=sequence.withLock{$0+=1;return $0}
            guard try await store.replaceLive(note.header.id,captureGeneration:"replay",languageRevision:0,sequence:n,source:source,lines:lines,
                speakers:liveSpeakers(me:"Me",others:"Others")) != nil else {throw CancellationError()}
            let at=log.now();published.withLock{$0.append((source,at))}
        },gap:{source,count in gaps.withLock{$0[source,default:0]+=count}},observed:{source,words,at in
            firstSeen.withLock {seen in for w in words where seen["\(source.rawValue)-\(w.id)"]==nil {seen["\(source.rawValue)-\(w.id)"]=(source,w.word,at)}}
        },blank:{source,count in blanks.withLock{$0[source,default:0]+=count}},closed:{source,window in
            let at=log.now();closed.withLock{$0.append((source,window,at))}
        })
        // The feeder delivers `feed` samples per block, each block when its last sample is due.
        let start=log.now(),replayCPU=cpuSeconds()
        let feeder=Task.detached(priority:.userInitiated) {
            var block=0
            while block*setup.feed<total {
                let from=block*setup.feed,to=min(total,from+setup.feed)
                try await ContinuousClock().sleep(until:origin.advanced(by:.seconds(start+seconds(to))))
                for source in CaptureSource.allCases {tails[source]!.append(timelines[source]![from..<to])}
                fed.withLock{$0=to};block+=1
            }
        }
        do {try await runLive(pool:pool,key:key,sources:CaptureSource.allCases,config:live,transcript:setup.parameters.transcript,progress:progress,inputs:inputs,clock:clock)}
        catch is CancellationError {} // the feed ended during a window; a residual is left for the final run, as at Stop
        try await feeder.value
        let wall=log.now()-start,cpu=cpuSeconds()-replayCPU
        await pool.release(held)
        // Each word's latency from the moment its audio was fed, over every word published.
        let words=firstSeen.withLock{$0}.values.sorted{($0.source.rawValue,$0.word.start)<($1.source.rawValue,$1.word.start)}
        let reference=try String(contentsOf:setup.file.deletingPathExtension().appendingPathExtension("txt"),encoding:.utf8)
        var sources:[String:Any]=[:],windows:[[String:Any]]=[],overlaps=0,decodedSamples=0
        let calls=log.list.withLock{$0},closures=closed.withLock{$0},publications=published.withLock{$0}
        for source in CaptureSource.allCases {
            let mine=words.filter{$0.source==source}
            let latency=mine.map{$0.at-(start+$0.word.end)}
            let hypothesis=normalizedWords(mine.map(\.word.text).joined(separator:" ")),truth=normalizedWords(reference)
            let errors=wordDistance(truth,hypothesis)
            // With the reference's word times (`DELIA_LIVE_TIMES`), each reference word's first matching publication:
            // the same normalized text starting within 1 s. A diagnostic only; the gate counts every published word.
            var matched:[String:Any]=["available":false]
            if let times=environment["DELIA_LIVE_TIMES"] {
                struct Times:Decodable {struct Word:Decodable {let text:String,start:Double,end:Double};let words:[Word]}
                let truth=try JSONDecoder().decode(Times.self,from:Data(contentsOf:URL(filePath:times))).words
                let lead=source == .microphone ? 0:seconds(setup.shift)
                var first:[Int:Double]=[:]
                for word in mine.sorted(by:{$0.at<$1.at}) {
                    let text=normalizedWords(word.word.text).joined()
                    let candidates=truth.indices.filter{first[$0]==nil && normalizedWords(truth[$0].text).joined()==text && abs(truth[$0].start+lead-word.word.start)<=1}
                    if let best=candidates.min(by:{abs(truth[$0].start+lead-word.word.start)<abs(truth[$1].start+lead-word.word.start)}) {
                        first[best]=word.at-(start+truth[best].end+lead)
                    }
                }
                matched=["available":true,"latency":distribution(Array(first.values)) as Any,"referenceWords":truth.count,
                    "unmatched":truth.count-first.count,"coverage":Double(first.count)/Double(max(1,truth.count))]
            }
            sources[source.rawValue]=["latency":distribution(latency) as Any,"referenceMatched":matched,"errors":errors,"referenceWords":truth.count,"hypothesisWords":hypothesis.count,
                "wer":Double(errors)/Double(max(1,truth.count)),"blankSeconds":seconds(blanks.withLock{$0[source] ?? 0}),
                "gapSeconds":seconds(gaps.withLock{$0[source] ?? 0}),"largestBufferSeconds":seconds(tails[source]!.state.withLock{$0.largest})]
            // Each closed window with its decodes (the first, then any blank recovery) between its closing and the next
            // window's, and the source's first publication after its last decode.
            let mineClosed=closures.filter{$0.source==source}
            var end=0
            for (n,item) in mineClosed.enumerated() {
                let next=n+1<mineClosed.count ? mineClosed[n+1].at:Double.infinity
                let decodes=calls.filter{$0.source==source && $0.start>=item.at && $0.start<next}
                let publishedAt=decodes.last.flatMap{last in publications.first{$0.source==source && $0.at>=last.end && $0.at<=next}?.at}
                if item.window.start<end {overlaps+=1};end=item.window.end
                if !decodes.isEmpty {decodedSamples+=item.window.count}
                windows.append(["source":source.rawValue,"start":seconds(item.window.start),"end":seconds(item.window.end),"silent":item.window.silent,
                    "closed":item.at-start,"decodes":decodes.map{["start":$0.start-start,"end":$0.end-start,"count":$0.count,"words":$0.words]},
                    "recoveries":max(0,decodes.count-1),"published":publishedAt.map{$0-start as Any} ?? NSNull()])
            }
        }
        let result:[String:Any]=["variant":setup.settings.variant,"set":key,"file":setup.file.lastPathComponent,"fileSHA256":try sha256(setup.file),
            "fileSeconds":seconds(setup.audio.count),"timelineSeconds":seconds(total),"shiftSeconds":seconds(setup.shift),"tailSeconds":seconds(setup.tail),
            "feedSeconds":seconds(setup.feed),"loadSeconds":loaded-loadStart,"warmSeconds":warmed-loaded,"replayWallSeconds":wall,"replayCPUSeconds":cpu,
            "processCPUSecondsFromLoad":cpuSeconds()-processStart,"decodes":calls.filter{$0.count>0}.count,
            "recoveries":windows.map{$0["recoveries"] as? Int ?? 0}.reduce(0,+),"windowCount":windows.count,"overlaps":overlaps,"decodedAudioRatio":Double(decodedSamples)/Double(2*total),
            "apiInputRatio":Double(calls.map(\.count).reduce(0,+))/Double(2*total),"sources":sources,"windows":windows,
            "words":words.map{["source":$0.source.rawValue,"text":$0.word.text,"start":$0.word.start,"end":$0.word.end,"published":$0.at-start,"latency":$0.at-(start+$0.word.end)]}]
        try setup.write(result)
        // The gate: per-word p95 at most the configured latency on each source, and no window decoded twice.
        for source in CaptureSource.allCases {
            let p95=((sources[source.rawValue] as? [String:Any])?["latency"] as? [String:Double])?["p95"]
            #expect(p95 != nil && p95! <= live.maximumLatencySeconds,"\(source.rawValue) p95 \(p95 ?? -1)")
        }
        #expect(overlaps==0);#expect(await pool.admission.occupancy().isEmpty)
    }
    // spec: recording R34 R35
    @Test(.enabled(if:hardware),.timeLimit(.minutes(60))) func afterStopFileDecodeOfTheLiveReplay() async throws {
        let setup=try Setup(),log=Calls(),pool=setup.pool(log:log),key=setup.parameters.engineKey,plan=setup.parameters.chunkPlan
        let processStart=cpuSeconds(),loadStart=log.now()
        let lease=try await pool.acquire(key,priority:.utility)
        let loaded=log.now()
        _=try await pool.decode(lease,[Float](repeating:0.001,count:samples(setup.settings.live.minimumInputSeconds)),at:0,priority:.utility)
        let warmed=log.now(),start=log.now(),cpu=cpuSeconds()
        var words=0,chunks=0
        for source in CaptureSource.allCases {
            let timeline=setup.timeline(source)
            // As the run after Stop: each chunk with sound once, at `.utility`, the engine padding a short one.
            for chunk in planChunks(timeline,plan:plan) where !chunk.silent {
                words+=try await pool.decode(lease,Array(timeline[chunk.offset..<chunk.offset+chunk.count]),at:seconds(chunk.offset),priority:.utility).count;chunks+=1
            }
        }
        let wall=log.now()-start,used=cpuSeconds()-cpu
        await pool.release(lease)
        try setup.write(["variant":setup.settings.variant,"set":key,"file":setup.file.lastPathComponent,"fileSHA256":try sha256(setup.file),
            "timelineSeconds":seconds(setup.timeline(.microphone).count),"sources":2,"loadSeconds":loaded-loadStart,"warmSeconds":warmed-loaded,
            "decodeWallSeconds":wall,"decodeCPUSeconds":used,"processCPUSecondsFromLoad":cpuSeconds()-processStart,"chunks":chunks,"words":words])
        #expect(words>0)
    }
}
