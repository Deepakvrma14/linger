import AppKit
import LingerCore
import SwiftTerm
import Testing
@testable import Linger

private let postgres = "/opt/homebrew/opt/postgresql@18/bin"

/// With a real Postgres of their own, reachable only through a file in the test's folder. Skipped where none is installed.
extension Windows {
@MainActor @Suite(.serialized, .enabled(if: FileManager.default.isExecutableFile(atPath: postgres + "/initdb"))) struct DatabaseLiveTests {
    private func server(_ files: [String: String] = [:], _ body: (Rig, String) async -> Void) async {
        let r = Rig(nil, files), home = r.home.url.path, data = home + "/pg"
        func pg(_ program: String, _ a: [String]) { let x = Command.run(postgres + "/" + program, a, environment: ["PATH": "/usr/bin:/bin", "LC_ALL": "C", "HOME": home], seconds: 60); #expect(x.worked, "\(program) \(x.errors.suffix(500))") }
        pg("initdb", ["-D", data, "-A", "trust", "-U", "me", "--no-sync", "--no-locale", "-E", "UTF8"])
        pg("pg_ctl", ["-D", data, "-l", home + "/pg.log", "-w", "-o", "-c listen_addresses='' -c unix_socket_directories=\(home) -c fsync=off", "start"])
        await body(r, home)
        pg("pg_ctl", ["-D", data, "-m", "immediate", "stop"]); r.end()
    }
    private func open(_ r: Rig, _ name: String) async -> String {
        r.model.databases.refresh(); r.model.databases.open(r.model.databases[name]!); let id = r.here
        #expect(await r.wait { psqlWaits(r.controller(id).view.lineBeforeCursor) }, "\(r.screen(id))"); return id
    }

    @Test func productionIsReadOnlyUntilSomeoneAllowsChanges() async {
        // The prompt someone has set for themselves must not confuse Linger, and the rest of their settings still counts.
        await server([".psqlrc": "\\set PROMPT1 'mine> '\n\\set greeting hello\n\\timing on\n"]) { r, home in
            r.home.write("config/databases.conf", "[prod]\nhost = \(home)\nuser = me\ndatabase = postgres\n"); let id = await open(r, "prod")
            #expect(r.record(id).startedCareful && r.record(id).allowsChanges != true && r.model.notices[id] == nil, "\(r.model.notices)")
            r.type("\\echo :greeting\r", in: id); #expect(await r.wait { r.screen(id).contains("\nhello") }, "\(r.screen(id))")
            r.type("create table t (a int);\r", in: id); #expect(await r.wait { r.screen(id).contains("cannot execute CREATE TABLE in a read-only transaction") }, "\(r.screen(id))")
            // Changing the file doesn't change what is open already.
            r.home.write("config/databases.conf", "[prod]\nhost = \(home)\nuser = me\ndatabase = postgres\ncareful = no\n"); r.model.databases.refresh(); #expect(r.model.databases.isCareful(r.record(id)) && !r.model.databases.allowsChanges(r.record(id)))
            r.model.ask = { _, _, _, _, then in then(true) }; r.model.databases.allowChanges(id, true); #expect(await r.wait { r.model.databases.allowsChanges(r.record(id)) }, "\(r.screen(id))")
            r.type("create table t (a int);\r", in: id); #expect(await r.wait { r.screen(id).contains("\nCREATE TABLE") }, "\(r.screen(id))")
        }
    }

    @Test func oneThatWasOpenBeforeItBecameCarefulIsNotCalledReadOnly() async {
        await server { r, home in
            r.home.write("config/databases.conf", "[shop]\nhost = \(home)\nuser = me\ndatabase = postgres\n"); let id = await open(r, "shop")
            r.home.write("config/databases.conf", "[shop]\nhost = \(home)\nuser = me\ndatabase = postgres\ncareful = yes\n"); r.model.databases.refresh()
            #expect(r.model.databases.isCareful(r.record(id)) && r.model.databases.allowsChanges(r.record(id)))
            r.model.databases.allowChanges(id, false); #expect(await r.wait { !r.model.databases.allowsChanges(r.record(id)) }, "\(r.screen(id))")
        }
    }

    @Test func aPoolThatIgnoresReadOnlyIsNoticed() async {
        await server(["pool.py": Self.pool]) { r, home in
            let pool = Process(); pool.executableURL = URL(fileURLWithPath: "/usr/bin/python3"); pool.arguments = ["-I", home + "/pool.py", home]; try! pool.run()
            #expect(await r.wait { FileManager.default.fileExists(atPath: home + "/.s.PGSQL.6432") })
            r.home.write("config/databases.conf", "[prod]\nhost = \(home)\nport = 6432\nuser = me\ndatabase = postgres\n"); let id = await open(r, "prod")
            #expect(await r.wait { r.model.databases.allowsChanges(r.record(id)) }, "\(r.screen(id))")
            #expect(r.model.notices[id]?.text == "“prod” can’t be opened read-only, most likely because this is the address of a connection pool. Changes are possible here.", "\(r.model.notices)")
            pool.terminate()
        }
    }

    /// Stands between psql and the server, and leaves out what it doesn't know, as some connection pools do.
    private static let pool = """
    import socket, struct, sys, threading
    home = sys.argv[1]; s = socket.socket(socket.AF_UNIX); s.bind(home + '/.s.PGSQL.6432'); s.listen(5)
    def copy(a, b):
        try:
            while True:
                d = a.recv(65536)
                if not d: break
                b.sendall(d)
        except OSError: pass
        for x in (a, b):
            try: x.shutdown(socket.SHUT_RDWR)
            except OSError: pass
    def serve(c):
        while True:
            n = struct.unpack('!I', c.recv(4))[0]; body = b''
            while len(body) < n - 4: body += c.recv(n - 4 - len(body))
            if struct.unpack('!I', body[:4])[0] in (80877103, 80877104): c.sendall(b'N'); continue
            break
        v = body[4:].split(b'\\0'); pairs = [(v[i], v[i + 1]) for i in range(0, len(v) - 1, 2) if v[i]]
        new = body[:4] + b''.join(k + b'\\0' + x + b'\\0' for k, x in pairs if k != b'options') + b'\\0'
        u = socket.socket(socket.AF_UNIX); u.connect(home + '/.s.PGSQL.5432'); u.sendall(struct.pack('!I', len(new) + 4) + new)
        threading.Thread(target=copy, args=(c, u), daemon=True).start(); copy(u, c)
    while True: threading.Thread(target=serve, args=(s.accept()[0],), daemon=True).start()
    """
}
}
