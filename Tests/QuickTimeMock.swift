private struct FakeRunningApp: Equatable {
    let isTerminated = false
    let processIdentifier: pid_t = 99
    static let current = FakeRunningApp()
}
private enum Fake {
    typealias D = NSAppleEventDescriptor
    static func key(_ code: String) -> OSType { code.utf8.reduce(0) { $0 << 8 | OSType($1) } }
    static var writes = [(Int,OSType,Double)]()
    static var deny = false

    static func request(_ event: D) throws -> D {
        let reply = D(eventClass:key("aevt"),eventID:key("ansr"),targetDescriptor:nil,returnID:-1,transactionID:0)
        if deny {
            reply.setParam(D(int32:-1743),forKeyword:key("errn"))
            return reply
        }
        let direct = event.paramDescriptor(forKeyword: key("----"))!
        let property = direct.forKeyword(key("seld"))!.typeCodeValue
        let container = direct.forKeyword(key("from"))!
        if property == key("ID  ") {
            precondition(container.forKeyword(key("want"))!.typeCodeValue == key("cwin"))
            precondition(container.forKeyword(key("form"))!.enumCodeValue == key("indx"))
            let list = D.list()
            list.insert(D(int32: 812),at:1)
            list.insert(D(int32: 93),at:2)
            list.insert(D(int32: 55),at:3)
            reply.setParam(list,forKeyword:key("----"))
            return reply
        }
        precondition(container.forKeyword(key("seld"))!.typeCodeValue == key("docu"))
        let win = container.forKeyword(key("from"))!
        precondition(win.forKeyword(key("want"))!.typeCodeValue == key("cwin"))
        precondition(win.forKeyword(key("form"))!.enumCodeValue == key("ID  "))
        let id = Int(win.forKeyword(key("seld"))!.int32Value)
        if id == 55 {
            reply.setParam(D(int32:-1728),forKeyword:key("errn"))
            return reply
        }
        if event.eventID == key("setd") {
            let val = event.paramDescriptor(forKeyword:key("data"))!
            writes.append((id,property,property == key("volu") ? val.doubleValue : val.booleanValue ? 1 : 0))
            return reply
        }
        precondition(event.eventID == key("getd"))
        let value:D
        switch property {
        case key("pnam"): value = D(string:"合成 \(id)")
        case key("volu"): value = D(double:id==812 ? 0.738 : 0.81)
        case key("mute"): value = D(boolean:id==812)
        case key("play"): value = D(boolean:id != 812)
        default: fatalError("Unexpected read")
        }
        reply.setParam(value,forKeyword:key("----"))
        return reply
    }
}
@main private struct Tests {
    @MainActor static func main() async throws {
        let quick = QuickTimeWindows()
        quick.refresh()
        try await Task.sleep(nanoseconds:150_000_000)
        precondition(quick.windows.count == 2)
        precondition(quick.windows[0] == MovieWindow(id:812,name:"合成 812",volume:74,muted:true,playing:false))
        precondition(!quick.hasChanges)
        quick.setVolume(id: 52, volume: 100)
        for i in 1...50 { quick.setVolume(id:812,volume:i) }
        precondition(quick.hasChanges && quick.windows[0].volume == 50 && !quick.windows[0].muted)
        try await Task.sleep(nanoseconds:150_000_000)
        precondition(Fake.writes.count == 2 && Fake.writes.allSatisfy { $0.0 == 812 })
        precondition(Fake.writes[0].2 == 0.5 && Fake.writes[1].2 == 0)
        quick.restoreAll()
        precondition(!quick.hasChanges && Fake.writes.count == 4)
        precondition(Fake.writes[2].2 == 0.738 && Fake.writes[3].2 == 1)
        quick.setVolume(id: 93, volume: -10)
        precondition(quick.windows[1].muted)
        try await Task.sleep(nanoseconds:150_000_000)
        precondition(Fake.writes.count == 6 && Fake.writes[4].0==93 && Fake.writes[4].2 == 0 && Fake.writes[5].2 == 1)
        quick.stop()
        precondition(quick.windows.isEmpty && !quick.hasChanges)
        precondition(Fake.writes.count == 8 && Fake.writes[6].2 == 0.81 && Fake.writes[7].2 == 0)
        Fake.deny = true
        quick.refresh()
        try await Task.sleep(nanoseconds:150_000_000)
        precondition(quick.error?.contains("自动化") == true)
        print("PASS mock QuickTime, window selection, 50 fast changes, exact restore, errors")
    }
}
