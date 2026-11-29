%% Entry point and node start-up.
-module(chat).
-export([start/0, go_online/2]).

%% Called via `erl -pa ebin -s chat start`. Returns at once (so the boot
%% sequence can finish); the GUI runs in its own process and the VM
%% stops when the window is closed or the login is cancelled.
start() ->
    spawn(fun run/0),
    ok.

run() ->
    case chat_gui:start() of
        {ok, Pid} ->
            Ref = monitor(process, Pid),
            receive {'DOWN', Ref, process, Pid, _} -> ok end;
        {error, _} ->
            ok
    end,
    init:stop().

%% Turns this (non-distributed) VM into the node Username@localhost-name
%% with the given cookie. Must run before chat_server starts.
%%   ok | {error, empty | too_long | bad_chars | empty_cookie | name_taken
%%                | no_epmd | no_distribution}
go_online(Username, Cookie) ->
    maybe
        ok ?= chat_util:validate_username(Username),
        ok ?= check_cookie(Cookie),
        {ok, Names} ?= epmd_names(),
        ok ?= check_name_free(Username, Names),
        ok ?= start_node(Username),
        true = erlang:set_cookie(list_to_atom(Cookie)),
        ok
    end.

check_cookie("") -> {error, empty_cookie};
check_cookie(_) -> ok.

check_name_free(Username, Names) ->
    case lists:keymember(Username, 1, Names) of
        true -> {error, name_taken};
        false -> ok
    end.

start_node(Username) ->
    case net_kernel:start([list_to_atom(Username), shortnames]) of
        {ok, _} -> ok;
        {error, _} -> {error, no_distribution}
    end.

%% Names registered with this host's epmd, starting epmd first if needed.
epmd_names() ->
    case net_adm:names() of
        {ok, Names} -> {ok, Names};
        {error, _} -> start_epmd()
    end.

%% epmd is not normally on PATH on Windows (only erl/erlc are), so look in
%% this Erlang install first, then on PATH (some Linux packages put it in
%% /usr/bin). "-daemon" returns at once; it exits non-zero if an epmd is
%% already running, which is fine. If epmd still isn't up afterwards,
%% net_kernel:start fails and go_online returns no_distribution.
start_epmd() ->
    maybe
        {ok, Exe} ?= chat_util:find_epmd(epmd_dirs()),
        ok ?= run_epmd(Exe),
        %% A freshly started epmd has no names registered yet.
        {ok, []}
    end.

epmd_dirs() ->
    ErtsBin = filename:join([code:root_dir(),
                             "erts-" ++ erlang:system_info(version), "bin"]),
    Sep = case os:type() of {win32, _} -> ";"; _ -> ":" end,
    [ErtsBin | string:lexemes(os:getenv("PATH", ""), Sep)].

run_epmd(Exe) ->
    try open_port({spawn_executable, Exe}, [{args, ["-daemon"]}, exit_status]) of
        Port -> receive {Port, {exit_status, _}} -> ok after 5000 -> ok end
    catch
        error:_ -> {error, no_epmd}
    end.
