import Testing
@testable import LingerCore

@Suite struct TypedTests {
    private func words(_ line: String) -> [String] { Typed(line).words }

    @Test func wordsUpToTheCursor() {
        #expect(words("git che") == ["git", "che"])
        #expect(words("git ") == ["git", ""], "a space starts the next word")
        #expect(words("  ls") == ["ls"] && words("") == [""])
    }
    @Test func onlyTheCommandTheCursorIsIn() {
        #expect(words("cd api && npm run d") == ["npm", "run", "d"])
        #expect(words("ps aux | grep no") == ["grep", "no"] && words("a; b") == ["b"] && words("a & b") == ["b"])
        #expect(words("echo $(git sta") == ["git", "sta"] && words("echo `git sta") == ["git", "sta"])
    }
    @Test func quotesAndBackslashes() {
        #expect(words("cd My\\ Fol") == ["cd", "My Fol"])
        #expect(words("cd 'My Fol") == ["cd", "My Fol"] && Typed("cd 'My Fol").quote == "'")
        #expect(words("echo \"a | b\" c") == ["echo", "a | b", "c"] && Typed("echo \"a\" c").quote == nil)
        #expect(Typed("cd My\\ Fol").raw == "My\\ Fol" && Typed("cd 'My Fol").raw == "'My Fol")
    }
    @Test func whatStandsBeforeACommandIsNotTheCommand() {
        #expect(words("sudo systemctl re") == ["systemctl", "re"] && words("sudo -u deploy systemctl re") == ["systemctl", "re"])
        #expect(words("PORT=3000 npm run ") == ["npm", "run", ""] && words("time git pul") == ["git", "pul"])
        #expect(words("sudo") == ["sudo"] && words("sudo -") == ["sudo", "-"], "unless it is all there is")
    }
    @Test func aRedirectWantsAFile() {
        #expect(Typed("cat a > b").isFile && Typed("wc < no").word == "no" && !Typed("cat a").isFile)
        #expect(Typed("make 2>&1 | tee lo").words == ["tee", "lo"])
    }
}

@Suite struct SecretTests {
    @Test(arguments: [
        "PGPASSWORD=hunter2 psql -h db", "export API_KEY=abc", "curl -H 'Authorization: Bearer abc.def' https://x", "psql postgres://me:pw@host/db",
        "mysql -u root -phunter2", "sshpass -p hunter2 ssh x", "curl -u me:pw https://x", "docker login --password hunter2", "echo hunter2 | sudo -S ls",
        "gh auth login --with-token ghp_abcdefghijklmnopqrstuvwxyz0123456789", "aws configure set aws_access_key_id AKIAIOSFODNN7EXAMPLE",
        "export GITLAB=glpat-abcdefghij1234567890", "node x.js sk-ant-api03-abcdefghij", "kubectl create secret generic x", "echo dGhpc0lzQVZlcnlMb25nU2VjcmV0VmFsdWUxMjM0NTY3ODkw",
        "redis-cli -a hunter2", "openssl enc -k hunter2", "claude auth login --token abc", "curl https://x/?token=abc",
        "aws configure set aws_secret_access_key wJalrXUtnFEMI", "aws configure set profile.x.aws_session_token abc", "docker login -u me -p hunter2 registry", "helm registry login x -p hunter2", "mongosh -u me -p hunter2", "mongodump --uri x -p hunter2",
        "vault login hvs.abc", "vault kv put secret/x value=1", "gh secret set NAME --body x", "fly secrets set A=b", "heroku config:set KEY=abc", "export STRIPE_KEY=abc", "echo sk_live_abcdefgh", "echo hunter2 | docker login --password-stdin -u me",
        "git clone https://0123456789abcdef0123456789@host/x", "ldapsearch -D me -w hunter2", "sqlcmd -S h -U me -P hunter2", "smbclient //h/x -U me%hunter2", "sqlplus me/hunter2@db", "bw unlock hunter2", "snowsql -p hunter2",
    ]) func secrets(_ line: String) { #expect(looksSecret(line)) }

    @Test(arguments: [
        "git checkout 2ac12e98beadedc67cd56e622285a38f369075b8", "ssh warehouse-dev", "ssh -N -L 5173:localhost:5173 warehouse-dev", "npm run dev", "psql -h db -U me sslmode=require",
        "cat tokens.md", "git commit -m 'Fix the password reset page'", "docker ps -a", "claude --resume", "cd ~/Code/secretary", "vim src/auth/password.ts", "scp -P 2222 a b:",
        "ls /Users/me/Library/Application-Support/SomeVeryLongFolderName/AnotherOne", "passwd", "claude auth status",
        "docker run -p 3000:3000 x", "docker compose -p shop up", "docker login", "aws configure", "aws configure set region eu-west-1", "vault status", "gh secret list", "mkdir -p a/b", "psql -p 5433 -h db", "ssh -p 2222 x", "git log -p src/token.ts",
        "git clone https://github.com/a/b", "git commit -m 'set the secret santa page'", "nmap -p 22 host", "bw sync", "kubectl get secrets",
    ]) func notSecrets(_ line: String) { #expect(!looksSecret(line)) }
}
