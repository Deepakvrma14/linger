import Foundation

/// What can follow everyday commands, in plain words.
struct CommandGuide: Sendable {
    enum Kind: Equatable, Sendable { case folder, file, copy, branch, machine, script, service, any, one([String])
        /// A name that must not be taken yet.
        case new
        /// An earlier conversation with Claude.
        case chat
    }
    struct Row: Equatable, Sendable { var name: String, text: String, takes: [Kind]; var isOption: Bool { name.hasPrefix("-") } }
    struct Entry: Equatable, Sendable { var takes: [Kind] = []; var repeats = false; var rows: [Row] = [] }

    static let everyday = CommandGuide(text)
    /// In the order of the text, so the usual ones come first.
    private(set) var names: [String] = []
    private var entries: [String: Entry] = [:]
    subscript(path: String) -> Entry? { entries[path] }

    /// "git add <file…> | What it does". Indented lines are what can follow the line above them.
    init(_ text: String) {
        var path = ""
        for line in text.split(separator: "\n") {
            let halves = line.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            var words = halves[0].split(separator: " ").map(String.init), takes: [Kind] = [], repeats = false
            while let last = words.last, last.hasPrefix("<") {
                if last.hasSuffix("…>") { repeats = true }
                takes.insert(Self.kind(last.trimmingCharacters(in: CharacterSet(charactersIn: "<>…"))), at: 0); words.removeLast()
            }
            let name = words.joined(separator: " "), about = halves.count > 1 ? halves[1] : ""
            if line.hasPrefix(" ") {
                entries[path]!.rows.append(Row(name: name, text: about, takes: takes))
                if !name.hasPrefix("-") { let deeper = path + " " + name; entries[deeper, default: Entry()].takes = takes; entries[deeper]!.repeats = repeats }
            } else {
                path = name
                if words.count == 1 { names.append(name) }
                var entry = entries[path] ?? Entry()
                if !takes.isEmpty { entry.takes = takes; entry.repeats = repeats }
                entries[path] = entry
            }
        }
    }

    private static func kind(_ word: String) -> Kind {
        switch word {
        case "folder": .folder
        case "file": .file
        case "copy": .copy
        case "branch": .branch
        case "machine": .machine
        case "script": .script
        case "service": .service
        case "any": .any
        case "new": .new
        case "chat": .chat
        default: .one(word.split(separator: ",").dropFirst().map(String.init))
        }
    }

    private static let text = """
    git
      status | What has changed
      pull | Get the newest changes
      push | Send your commits
      checkout <branch> | Go to another branch
      add <file…> | Choose files for the next commit
      commit | Save the chosen changes
      branch | List, make or delete branches
      log | The commits so far
      diff <file…> | What exactly changed
      switch <branch> | Go to another branch
      stash | Put changes aside for now
      merge <branch> | Bring another branch into this one
      fetch | Look for news without changing your files
      clone <any> | Copy a project from a server
      reset | Go back to an earlier state
      restore <file…> | Undo changes in files
      rebase <branch> | Move your commits on top of another branch
      remote | The servers this project knows
      show <any> | One commit in full
      cherry-pick <any> | Copy one commit to this branch
      revert <any> | Undo a commit with a new one
      tag | Names for versions
      blame <file> | Who wrote which line
      init | Start a project here
      clean | Delete files git doesn't know
      worktree | Several branches in several folders
      config | Settings
    git pull
      --rebase | Put your commits on top of the new ones
      --ff-only | Only if nothing has to be merged
    git push
      -u <any> | Remember where this branch goes
      --force-with-lease | Replace what is there, unless someone else pushed
      --tags | Send version names too
    git checkout
      -b <new> | Make a new branch and go to it
      -- <file> | Undo changes in a file
    git switch
      -c <new> | Make a new branch and go to it
    git add
      -A | Everything in the project
      -p | Ask about every change
    git commit
      -m <any> | With this message
      -am <any> | All changed files, with this message
      --amend | Change the last commit
      --no-edit | Keep the message
    git branch
      -a | Those on the server too
      -d <branch> | Delete one that is merged
      -D <branch> | Delete one in any case
      -m <new> | Give this one another name
      --show-current | Where you are
    git log
      --oneline | One line each
      -p | With what changed
      --stat | With the files that changed
      --graph | Show how branches meet
    git diff
      --staged | What the next commit has
      --stat | Only which files, and how much
      --name-only | Only the names
    git stash
      pop | Bring the changes back
      list | What is put aside
      show | Look at it
      push | Put changes aside
      apply | Bring them back and keep a copy
      drop | Throw it away
      -u | New files too
    git merge
      --abort | Stop, and go back to before
      --continue | Go on after solving conflicts
      --no-ff | Always make a merge commit
    git rebase
      -i <any> | Pick and change commits
      --continue | Go on after solving conflicts
      --abort | Stop, and go back to before
      --skip | Leave this commit out
    git reset
      --soft <any> | Go back, keep the changes chosen
      --hard <any> | Go back and lose all changes
      HEAD~1 | The commit before the last
    git restore
      --staged <file> | Take it out of the next commit
    git remote
      -v | With addresses
      add <any> | Add one
      set-url <any> | Change an address
      remove <any> | Forget one
    git fetch
      --all | From every server
      --prune | Forget branches that are gone
    git clean
      -n | Only show what would go
      -fd | Delete files and folders for good
    git worktree
      add <folder> | Open a branch in another folder
      list | The ones there are
      remove <folder> | Take one away
    ssh <machine> | Work on another machine
      -L <any> | Bring a port from there here, like 5173:localhost:5173
      -N | Only the ports, no terminal
      -i <file> | Use this key
      -p <any> | Another port
      -v | Say what is going on
      -A | Use your keys from there
    claude
      --resume <chat> | Go on with an earlier conversation
      -r <chat> | Go on with an earlier conversation
      --continue | Go on with the latest one in this folder
      --model <one,opus,sonnet,haiku> | Choose the model
      --permission-mode <one,plan,acceptEdits,auto,manual,dontAsk> | When it has to ask
      --effort <one,low,medium,high,xhigh,max> | How hard it thinks
      --add-dir <folder> | One more folder it may use
      --name <any> | Give this conversation a name
      --worktree <any> | Work in a copy of the project
      --from-pr <any> | Go on from a pull request
      --fork-session | Continue as a copy
      --print <any> | Answer once and stop
      --background | Run without a terminal
      --dangerously-skip-permissions | Never ask before doing something
      --verbose | Show everything
      --help | All options
      auth | Who is signed in
      update | Get the newest version
      mcp | Tools it can use
      doctor | Check the installation
      agents | Those in the background
      attach <any> | Open one from the background
      logs <any> | What one in the background says
      stop <any> | Stop one in the background
      plugin | Add-ons
    claude auth
      status | Who is signed in
      login | Sign in
      logout | Sign out
    claude mcp
      list | The ones there are
      add <any> | Add one
      remove <any> | Take one away
    cd <folder> | Go to a folder
    ls <file…> | What is in a folder
      -la | All, with sizes and dates
      -lh | With readable sizes
      -lt | The newest first
      -a | Hidden ones too
    sudo
      -s | Stay administrator
      -u <any> | As another user
      -i | Log in as administrator
    ping
      -c <any> | Stop after so many
    curl
      -X <one,GET,POST,PUT,PATCH,DELETE> | What to do
      -H <any> | Add a header
      -d <any> | Send this
      -i | Show the answer's headers too
      -I | Only the headers
      -s | Without the progress bar
      -L | Follow to the new address
      -o <file> | Save it in a file
      -v | Show everything that happens
      -k | Don't check the certificate
      --max-time <any> | Give up after so many seconds
    npm
      run <script> | Start a script of this project
      install | Install what this project needs
      ci | Install exactly what was noted down
      test | Run the tests
      start | Start the project
      update | Get newer versions
      outdated | What has newer versions
      uninstall <any> | Take one out
      ls | What is installed
      audit | Look for known weak spots
      init | Start a project here
    npm install
      -D <any> | Only for development
      -g <any> | For the whole Mac
      --legacy-peer-deps | Don't mind versions that disagree
    npx
      vite | Development server
      tsc | Check the types
      eslint <file…> | Look for mistakes
      prettier | Tidy up code
      playwright | Browser tests
      prisma | Database tools
      serve | Show a folder as a website
    npx vite
      --host | Open to other devices
      --port <any> | Another port
      build | Make the finished version
      preview | Look at the finished version
    yarn <script>
      install | Install what this project needs
      add <any> | Add a package
      remove <any> | Take one out
    pnpm <script>
      install | Install what this project needs
      run <script> | Start a script of this project
      add <any> | Add a package
      dev | Development server
    bun <script>
      install | Install what this project needs
      run <script> | Start a script of this project
      add <any> | Add a package
    nano <file> | Edit a file
    vim <file…> | Edit a file
    vi <file…> | Edit a file
    cat <file…> | Show a file
    less <file> | Read a file page by page
    tail <file> | The end of a file
      -f <file> | Keep showing what is added
      -n <any> | So many lines
    head <file> | The beginning of a file
      -n <any> | So many lines
    rm <file…> | Delete for good
      -r | Folders too
      -f | Don't ask
      -rf <file> | Folders too, without asking
    mv <file…> | Move or rename
    cp <file…> | Copy
      -r | Folders too
    mkdir
      -p | With the folders above it
    touch
    open <file> | Open as in Finder
      -a <any> | With this app
      . | This folder
    code <file> | Open in VS Code
      . | This folder
    clear
    exit
    grep
      -r | In all folders below
      -i | Capitals don't matter
      -n | With line numbers
      -l | Only the names of files
      -v | Lines without it
      -E | With a pattern
    find <folder>
      -name <any> | By name
      -type <one,f,d> | Files or folders
      -mtime <any> | By age in days
      -size <any> | By size
      -delete | Delete what is found
    ps
      aux | Everything that runs
    kill
      -9 <any> | At once, without saving
    killall
    pkill
      -f <any> | Look at the whole command
    lsof
      -i <any> | Who uses a port, like :3000
    top
    htop
    du <file…>
      -sh <file> | Size of each
      -h | Readable sizes
    df
      -h | Readable sizes
    scp <copy…> | Copy between machines
      -r | Folders too
      -P <any> | Another port
      -i <file> | Use this key
    rsync <copy…> | Copy only what changed
      -avz | Keep dates and rights, compress
      --delete | Remove what is gone here
      --progress | Show how far it is
      --exclude <any> | Leave this out
      -n | Only show what it would do
    systemctl
      status <service> | How it is doing
      restart <service> | Stop and start again
      start <service> | Start
      stop <service> | Stop
      reload <service> | Read its settings again
      enable <service> | Start with the machine
      disable <service> | Don't start with the machine
      cat <service> | Its settings
      daemon-reload | Notice changed service files
      list-units | Everything that is loaded
    service <service> <one,restart,status,start,stop,reload>
    journalctl
      -u <service> | Of one service
      -f | Keep showing what is added
      -n <any> | So many lines
      --since <any> | From then on, like "1 hour ago"
      -xe | The latest, with explanations
      --no-pager | Everything at once
    docker
      ps | What is running
      logs <any> | What one says
      compose | Several together
      exec | Run something inside one
      images | The images here
      build <folder> | Make an image
      run <any> | Start a new one
      stop <any> | Stop one
      restart <any> | Stop and start again
      rm <any> | Delete one
      rmi <any> | Delete an image
      pull <any> | Get an image
      stats | How much each uses
      system | Space and clean-up
      network | Networks
      volume | Where data is kept
    docker ps
      -a | Stopped ones too
    docker logs
      -f <any> | Keep showing what is added
      --tail <any> | Only so many lines
    docker exec
      -it <any> | With a terminal
    docker system
      df | What takes up space
      prune | Delete what isn't used
    docker compose
      up | Start them
      down | Stop and remove them
      logs | What they say
      ps | How they are doing
      build | Make the images
      restart | Stop and start again
      pull | Get newer images
      exec <any> | Run something inside one
    docker compose up
      -d | In the background
      --build | Make the images first
    docker compose logs
      -f | Keep showing what is added
    psql
      -h <any> | Machine
      -U <any> | User
      -d <any> | Database
      -p <any> | Port
      -c <any> | Run one query
      -f <file> | Run a file
      -l | Which databases there are
    pg_dump
      -h <any> | Machine
      -U <any> | User
      -d <any> | Database
      -f <file> | Save in this file
      -s | Only the structure
    brew
      install <any> | Install
      upgrade | Get newer versions
      update | Look for newer versions
      list | What is installed
      search <any> | Find a name
      uninstall <any> | Remove
      info <any> | What it is
      services | Programs that keep running
      cleanup | Delete old versions
      doctor | Check for problems
    brew services
      list | How they are doing
      start <any> | Start
      stop <any> | Stop
      restart <any> | Stop and start again
    python3 <file>
      -m <one,venv,http.server,pip,json.tool> | Run a built-in tool
      -c <any> | Run this line
    pip3
      install | Install
      list | What is installed
      uninstall <any> | Remove
      freeze | What is installed, as a list for a file
    pip3 install
      -r <file> | Everything in a list
      -U <any> | The newest version
    node <file>
    go
      run <file> | Start it
      build | Make the program
      test | Run the tests
      get <any> | Add a package
      mod | Packages of this project
      fmt | Tidy up code
      vet | Look for mistakes
    go test
      ./... | Everything below here
      -v | Show every test
      -run <any> | Only these
    go build
      ./... | Everything below here
      -o <file> | Under this name
    go mod
      tidy | Add what is missing, drop what isn't used
      download | Get them all
    make
    gh
      pr | Pull requests
      issue | Issues
      repo | Projects
      run | What ran on GitHub
      auth | Who is signed in
    gh pr
      list | The open ones
      create | Make one
      view | Look at one
      checkout <any> | Get one here
      merge | Merge it
      status | Yours
      diff | What it changes
    gh run
      list | The latest
      watch | Follow one
      view | Look at one
    glab
      mr | Merge requests
      ci | Pipelines
      issue | Issues
      repo | Projects
      auth | Who is signed in
    glab mr
      list | The open ones
      create | Make one
      view | Look at one
      checkout <any> | Get one here
      merge | Merge it
    glab ci
      status | How it is going
      view | Look at it
    az
      login | Sign in
      account | Which subscription
      vm | Machines
      containerapp | Container apps
      webapp | Web apps
    kubectl
      get <one,pods,services,deployments,nodes,ingress> | List
      logs <any> | What one says
      describe <any> | Everything about one
      apply | Make it so
      exec | Run something inside one
      delete | Remove
    apt
      update | Look for newer versions
      upgrade | Get newer versions
      install <any> | Install
      remove <any> | Remove
      search <any> | Find a name
    nginx
      -t | Check the settings
      -s <one,reload,stop> | Tell the one that runs
    pm2
      list | What is running
      logs <any> | What they say
      restart <any> | Stop and start again
      stop <any> | Stop
      start <file> | Start
      save | Remember them for next time
    crontab
      -l | Show the plan
      -e | Change the plan
    chmod
      +x <file> | Make it a program
      -R | Everything inside too
    chown
      -R | Everything inside too
    tar
      -xzf <file> | Unpack
      -czf <any> | Pack
      -tzf <file> | Look inside
    unzip <file>
    zip
      -r | Folders too
    source <file>
    which
    man
    echo
    history
    whoami
    pwd
    date
    export
    whois
    dig
      +short | Only the answer
    nslookup
    traceroute
    uptime
    free
      -h | Readable sizes
    hostname
    tmux
      ls | The ones there are
      attach | Go back to one
      new | Start one
    diff <file…>
    wc <file…>
      -l | Count lines
    sort <file>
    uniq
    xargs
    sed
    awk
    jq
    tee <file>
    watch
    sleep
    caffeinate
    printf
    alias
    uname
      -a | Everything
    ifconfig
    netstat
    swift
      build | Make the program
      test | Run the tests
      run | Start it
      package | Packages of this project
    cargo
      run | Start it
      build | Make the program
      test | Run the tests
      add <any> | Add a package
    """
}
