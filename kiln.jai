// Git information comes from `git status --porcelain=v2` and
// `git tag --points-at HEAD` run in parallel plus a few file reads inside the
// git directory.
//
// `git rev-list` runs only when the remote branch with the local branch's name
// differs from upstream.
//
// All git commands share a timeout git_deadline, if it runs out git is killed
// and the prompt shows the branch read from .git/HEAD with ICON_PENDING.
//
// Outside a git repo no process is spawned.

RESET    :: "%f%k%b";
RESET_BG :: "%k";
BOLD     :: "%B";
FG_8     :: "%F{8}";
BG_8     :: "%K{8}";
BLACK    :: "%F{black}";
RED      :: "%F{red}";
GREEN    :: "%F{green}";
YELLOW   :: "%F{yellow}";
BLUE     :: "%F{blue}";
MAGENTA  :: "%F{magenta}";
CYAN     :: "%F{cyan}";

ICON_REMOTE      :: " ";
ICON_BRANCH      :: " ";
ICON_DETACHED    :: " ";
ICON_CONFLICTS   :: " ";
ICON_STAGED      :: " ";
ICON_UNSTAGED    :: " ";
ICON_UNTRACKED   :: " ";
ICON_BEHIND      :: " ";
ICON_AHEAD       :: " ";
ICON_PUSH_BEHIND :: " ";
ICON_PUSH_AHEAD  :: " ";
ICON_STASH       :: " ";
SEPARATOR        :: " ";
SEGMENT_END      :: " ";
PROMPT_CHAR      :: "❯ ";
ICON_PENDING     :: "… ";

GIT_TIMEOUT_MS :: 300;

Repo :: struct {
    gitdir:    string;
    commondir: string;
    workdir:   string;
}

Status :: struct {
    oid:       string;
    head:      string;
    upstream:  string;
    ahead:     int;
    behind:    int;
    stashes:   int;
    conflicts: int;
    staged:    int;
    unstaged:  int;
    untracked: int;
}

out: String_Builder;

emit :: inline (s: string) {
    append(*out, s);
}

emit_int :: inline (n: int) {
    print_to_builder(*out, "%", n);
}

emit_escaped :: (s: string) {
    for c: s {
        if c == #char "$" || c == #char "`" {
            append(*out, #char "\\");
        } else if c == #char "%" {
            append(*out, #char "%");
        }
        append(*out, c);
    }
}

emit_counter :: (color: string, icon: string, n: int) {
    if n <= 0 {
        return;
    }
    emit(color);
    emit(icon);
    emit_int(n);
    emit(" ");
}

path_exists :: (path: string) -> bool {
    st: stat_t;
    return stat(temp_c_string(path), *st) == 0;
}

is_dir :: (path: string) -> bool {
    st: stat_t;
    return stat(temp_c_string(path), *st) == 0 && S_ISDIR(st.st_mode);
}

read_file :: (path: string) -> string, bool {
    contents, ok := read_entire_file(path, log_errors = false);
    return contents, ok;
}

resolve :: (base: string, path: string) -> string {
    if path.count && path[0] == #char "/" {
        return path;
    }
    return join(base, "/", path);
}

parent_dir :: (dir: string) -> string {
    slash := find_index_from_right(dir, #char "/");
    if slash <= 0 {
        return "/";
    }
    return slice(dir, 0, slash);
}

find_repo :: (start: string) -> Repo, bool {
    repo: Repo;
    dir := start;

    while true {
        dotgit := join(ifx dir == "/" then "" else dir, "/.git");
        if is_dir(dotgit) {
            repo.gitdir  = dotgit;
            repo.workdir = dir;
            break;
        }

        contents, ok := read_file(dotgit);
        if ok && starts_with(contents, "gitdir: ") {
            repo.gitdir  = resolve(dir, trim(slice(contents, 8, contents.count - 8)));
            repo.workdir = dir;
            break;
        }

        if dir == "/" {
            return repo, false;
        }

        dir = parent_dir(dir);
    }

    repo.commondir = repo.gitdir;
    common, ok := read_file(join(repo.gitdir, "/commondir"));
    if ok {
        repo.commondir = resolve(repo.gitdir, trim(common));
    }

    return repo, true;
}

git_path :: (repo: Repo, suffix: string) -> string {
    return join(repo.gitdir, "/", suffix);
}

common_path :: (repo: Repo, suffix: string) -> string {
    return join(repo.commondir, "/", suffix);
}

git_workdir: string;

git_deadline: Apollo_Time;

git_start :: (args: ..string) -> *Process {
    cmd: [..]string;
    array_add(*cmd, "git", "--no-optional-locks");
    array_add(*cmd, ..args);

    process := New(Process);
    if !create_process(process, ..cmd, working_directory = git_workdir, capture_and_return_output = true) {
        return null;
    }

    return process;
}

git_finish :: (process: *Process) -> text: string, ok: bool, timed_out: bool {
    if !process {
        return "", false, false;
    }

    output:  String_Builder;
    discard: [4096]u8;

    while !process.output.eof || !process.error.eof {
        remaining_ms := to_milliseconds(git_deadline - current_time_monotonic());
        if remaining_ms <= 0 {
            kill_process(process);
            get_process_result(process);
            return "", false, true;
        }

        buffer := ensure_contiguous_space_and_return_available_range(*output);

        ok, bytes := read_from_process(process, buffer, discard, remaining_ms);
        if !ok {
            break;
        }

        advance_through_ensured_space(*output, bytes);
    }

    ok, result := get_process_result(process);
    if !ok || result.type != .EXITED || result.exit_code != 0 {
        return "", false, false;
    }

    return builder_to_string(*output), true, false;
}

git :: (args: .. string) -> string, bool {
    text, ok := git_finish(git_start(..args));
    return text, ok;
}

// text: output of `git status --porcelain=v2 --branch --show-stash`
// https://git-scm.com/docs/git-status#_porcelain_format_version_2
parse_status :: (text: string) -> Status {
    status: Status;

    for line: split(text, "\n") {
        if line.count < 2 {
            continue;
        }

        if line[0] == #char "#" {
            if starts_with(line, "# branch.oid ") {
                status.oid = slice(line, 13, line.count - 13);
            } else if starts_with(line, "# branch.head ") {
                status.head = slice(line, 14, line.count - 14);
            } else if starts_with(line, "# branch.upstream ") {
                status.upstream = slice(line, 18, line.count - 18);
            } else if starts_with(line, "# branch.ab ") {
                rest := slice(line, 13, line.count - 13);
                ahead: int;
                ahead, _, rest = to_integer(rest);
                status.ahead = ahead;
                if rest.count > 2 {
                    status.behind = to_integer(slice(rest, 2, rest.count - 2));
                }
            } else if starts_with(line, "# stash ") {
                status.stashes = to_integer(slice(line, 8, line.count - 8));
            }
            continue;
        }

        if line[0] == {
          case #char "1"; #through;
          case #char "2";
            if line.count < 4 {
                continue;
            }
            if line[2] != #char "." {
                status.staged   += 1;
            }
            if line[3] != #char "." {
                status.unstaged += 1;
            }
          case #char "u";
            status.conflicts += 1;
          case #char "?";
            status.untracked += 1;
        }
    }

    return status;
}

emit_remote :: (repo: Repo) {
    config, ok := read_file(common_path(repo, "config"));
    if !ok {
        return;
    }

    for line: split(config, "\n") {
        if starts_with(trim(line), "[remote \"origin\"]") {
            emit(GREEN);
            emit(ICON_REMOTE);
            return;
        }
    }
}

emit_head :: (status: Status) {
    if status.head == "(detached)" {
        emit(YELLOW);
        emit(ICON_DETACHED);
        emit(slice(status.oid, 0, min(8, status.oid.count)));
        emit(" ");
    } else {
        emit(BLUE);
        emit(ICON_BRANCH);
        emit_escaped(status.head);
        emit(" ");
    }
}

// tags: output of `git tag --points-at HEAD`
emit_tag :: (tags: string) {
    first := trim(split(tags, "\n")[0]);
    if !first {
        return;
    }

    emit(GREEN);
    emit("(");
    emit_escaped(first);
    emit(") ");
}

emit_tracking :: (status: Status) {
    if !status.upstream {
        return;
    }

    emit_counter(GREEN, ICON_BEHIND, status.behind);
    emit_counter(BLUE,  ICON_AHEAD,  status.ahead);

    slash := find_index_from_left(status.upstream, #char "/");
    if slash <= 0 || status.head == "(detached)" {
        return;
    }

    push_ref := join(slice(status.upstream, 0, slash), "/", status.head);
    if push_ref == status.upstream {
        return;
    }

    counts, ok := git("rev-list", "--left-right", "--count", join("HEAD...refs/remotes/", push_ref));
    if !ok {
        return;
    }

    ahead, _, rest := to_integer(counts);
    behind := to_integer(trim(rest));
    emit_counter(GREEN, ICON_PUSH_BEHIND, behind);
    emit_counter(BLUE,  ICON_PUSH_AHEAD,  ahead);
}

exists :: (repo: Repo, suffix: string) -> bool {
    return path_exists(git_path(repo, suffix));
}

read_trimmed :: (repo: Repo, suffix: string) -> string {
    contents, ok := read_file(git_path(repo, suffix));
    if !ok {
        return "";
    }
    return trim(contents);
}

emit_state :: (repo: Repo) {
    state, next, last: string;

    if exists(repo, "rebase-merge") {
        state = ifx exists(repo, "rebase-merge/interactive") then "rebase-i" else "rebase-m";
        next  = read_trimmed(repo, "rebase-merge/msgnum");
        last  = read_trimmed(repo, "rebase-merge/end");
    } else if exists(repo, "rebase-apply") {
        if exists(repo, "rebase-apply/rebasing") {
            state = "rebase";
            next  = read_trimmed(repo, "rebase-apply/next");
            last  = read_trimmed(repo, "rebase-apply/last");
        } else if exists(repo, "rebase-apply/applying") {
            state = "mailbox";
        } else {
            state = "mailbox-or-rebase";
        }
    } else if exists(repo, "MERGE_HEAD") {
        state = "merge";
    } else if exists(repo, "REVERT_HEAD") {
        state = ifx exists(repo, "sequencer/todo") then "revert-s" else "revert";
    } else if exists(repo, "CHERRY_PICK_HEAD") {
        state = ifx exists(repo, "sequencer/todo") then "cherry-s" else "cherry";
    } else if exists(repo, "BISECT_LOG") {
        state = "bisect";
    }

    if !state {
        return;
    }

    emit(RED);
    emit("(");
    emit(state);
    if next && last {
        emit(" ");
        emit(next);
        emit("/");
        emit(last);
    }
    emit(") ");
}

emit_status :: (status: Status) {
    emit_counter(RED,     ICON_CONFLICTS, status.conflicts);
    emit_counter(MAGENTA, ICON_STAGED,    status.staged);
    emit_counter(YELLOW,  ICON_UNSTAGED,  status.unstaged);
    emit_counter(GREEN,   ICON_UNTRACKED, status.untracked);
}

status_from_head_file :: (repo: Repo) -> Status {
    status: Status;
    head := read_trimmed(repo, "HEAD");
    if starts_with(head, "ref: refs/heads/") {
        status.head = slice(head, 16, head.count - 16);
    } else {
        status.head = "(detached)";
        status.oid  = head;
    }
    return status;
}

emit_git :: () {
    repo, found := find_repo(get_working_directory());
    if !found {
        return;
    }

    git_workdir  = repo.workdir;
    git_deadline = current_time_monotonic() + milliseconds_to_apollo(GIT_TIMEOUT_MS);

    tag_process := git_start("tag", "--points-at", "HEAD");
    text, ok, timed_out := git_finish(git_start("status", "--porcelain=v2", "--branch", "--show-stash"));
    tags, tags_ok := git_finish(tag_process);

    if timed_out {
        emit(BLACK);
        emit(SEPARATOR);
        emit_remote(repo);
        emit_head(status_from_head_file(repo));
        emit(YELLOW);
        emit(ICON_PENDING);
        emit_state(repo);
        return;
    }

    if !ok {
        return;
    }

    status := parse_status(text);

    emit(BLACK);
    emit(SEPARATOR);
    emit_remote(repo);
    emit_head(status);
    if tags_ok {
        emit_tag(tags);
    }
    emit_tracking(status);
    emit_counter(YELLOW, ICON_STASH, status.stashes);
    emit_state(repo);
    emit_status(status);
}

main :: () {
    context.logger = (message: string, data: *void, info: Log_Info) {};

    args := get_command_line_arguments();
    prompt_color := ifx args.count > 1 && to_integer(args[1]) != 0 then RED else GREEN;

    emit(BOLD);
    emit(BG_8);
    emit(CYAN);
    emit(" %~ ");
    emit_git();
    emit(RESET_BG);
    emit(FG_8);
    emit(SEGMENT_END);
    emit("\n");
    emit(prompt_color);
    emit(PROMPT_CHAR);
    emit(RESET);

    write_builder(*out);
}

#import "Basic";
#import "String";
#import "File";
#import "Process";
#import "POSIX";
