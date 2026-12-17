import Foundation

/// Stands between Linger and the tests' own Postgres, and does what a bad network does, at one certain step. It can only be reached through a file in its folder.
@MainActor final class BadNetwork {
    let folder: String
    private let process = Process()
    private var count = 0

    init() {
        folder = "/private/tmp/lgnet-\(getpid())-\(Int.random(in: 1000...9999))"; try! FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try! Self.program.write(toFile: folder + "/between.py", atomically: true, encoding: .utf8)
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3"); process.arguments = ["-I", folder + "/between.py", folder, LivePostgres.folder, folder + "/rule"]; try! process.run()
    }
    /// What goes wrong, and when. `match`: at the first step with this in it. `is`: at the first one that is exactly this. `step`: at this one, counted from now. Something else can be asked at the same time, so it has to be certain which one is meant. `mode`: "before" it arrives there, "after" it has, or it is there and nothing more is heard: "hang".
    func rule(_ what: String) { count += 1; let new = folder + "/new"; try! "{\"id\": \(count), \(what)}".write(toFile: new, atomically: true, encoding: .utf8); rename(new, folder + "/rule") }
    /// What has been sent since the last rule.
    var steps: [String] { ((try? String(contentsOfFile: folder + "/rule.log", encoding: .utf8)) ?? "").split(separator: "\n").map(String.init).filter { $0.hasPrefix("\(count) ") } }
    func end() { process.terminate(); try? FileManager.default.removeItem(atPath: folder) }

    private static let program = #"""
    import json, os, socket, struct, sys, threading, time
    here, there, control = sys.argv[1], sys.argv[2], sys.argv[3]
    listen = socket.socket(socket.AF_UNIX); listen.bind(here + '/.s.PGSQL.5432'); listen.listen(50)
    lock = threading.Lock(); state = {'id': None, 'n': 0, 'done': False, 'hang': False, 'cancels': False}
    log = open(control + '.log', 'a', buffering=1)

    def rule(text):
        """What to do with this step. Counts steps from the moment a new rule is there."""
        with lock:
            try: r = json.load(open(control))
            except Exception: return None, 0
            if r.get('id') != state['id']: state.update(id=r.get('id'), n=0, done=False, hang=False)
            state['n'] += 1; log.write(f"{state['id']} {state['n']} {text[:160]!r}\n")
            if state['done']: return None, r.get('delay', 0)
            hit = r['is'] == text if 'is' in r else r['match'] in text if 'match' in r else r.get('step') == state['n']
            if hit: state['done'] = True; state['hang'] = r['mode'] == 'hang'; state['cancels'] = bool(r.get('cancels')); return r['mode'], r.get('delay', 0)
            return None, r.get('delay', 0)

    def exact(s, n):
        b = b''
        while len(b) < n:
            d = s.recv(n - len(b))
            if not d: raise OSError('closed')
            b += d
        return b

    def end(*all):
        for s in all:
            try: s.shutdown(socket.SHUT_RDWR)
            except OSError: pass

    def serve(c):
        try:
            while True:
                n = struct.unpack('!I', exact(c, 4))[0]; body = exact(c, n - 4); code = struct.unpack('!I', body[:4])[0]
                if code in (80877103, 80877104): c.sendall(b'N'); continue
                break
            if code == 80877102 and state['hang']:
                if not state['cancels']: time.sleep(30)
                c.close(); return
            u = socket.socket(socket.AF_UNIX); u.connect(there + '/.s.PGSQL.5432'); u.sendall(struct.pack('!I', n) + body)
            if code == 80877102:
                try: u.recv(1)
                except OSError: pass
                u.close(); c.close(); return
            mute = threading.Event()
            def back():
                try:
                    while True:
                        d = u.recv(65536)
                        if not d: break
                        if not mute.is_set(): c.sendall(d)
                except OSError: pass
                if not mute.is_set(): end(c)
            threading.Thread(target=back, daemon=True).start()
            group = b''; text = ''; isFirst = True
            while True:
                head = exact(c, 5); kind = head[:1]; body = exact(c, struct.unpack('!I', head[1:])[0] - 4); group += head + body
                if kind in b'QP' and kind != b'p': text += body.decode('utf8', 'replace')
                if kind not in (b'Q', b'S', b'X', b'p'): continue
                what, delay = (rule(text.replace('\0', ' ').strip()) if kind in (b'Q', b'S') else (None, 0))
                if delay: time.sleep(delay)
                if what == 'before': end(c, u); return
                if what == 'after': mute.set(); u.sendall(group); time.sleep(0.25); end(c, u); return
                if what == 'hang': mute.set(); u.sendall(group); time.sleep(60); end(c, u); return
                u.sendall(group); group = b''; text = ''
        except OSError: pass
        finally:
            try: end(c); end(u)
            except Exception: pass

    while True: threading.Thread(target=serve, args=(listen.accept()[0],), daemon=True).start()
    """#
}
