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
%%   ok | {error, empty | too_long | bad_chars | name_taken | no_epmd
%%                | no_distribution}
go_online(Username, Cookie) ->
    case chat_util:validate_username(Username) of
        ok -> start_distribution(Username, Cookie);
        Error -> Error
    end.

start_distribution(Username, Cookie) ->
    case ensure_epmd() of
        ok -> start_node(Username, Cookie);
        Error -> Error
    end.

start_node(Username, Cookie) ->
    case name_taken(Username) of
        true ->
            {error, name_taken};
        false ->
            case net_kernel:start([list_to_atom(Username), shortnames]) of
                {ok, _} ->
                    erlang:set_cookie(list_to_atom(Cookie)),
                    ok;
                {error, _} ->
                    {error, no_distribution}
            end
    end.

name_taken(Username) ->
    case net_adm:names() of
        {ok, Names} -> lists:keymember(Username, 1, Names);
        {error, _} -> false
    end.

%% epmd is not normally on PATH on Windows (only erl/erlc are), so look in
%% this Erlang install first, then on PATH (some Linux packages put it in
%% /usr/bin). "-daemon" returns at once; it exits non-zero if an epmd is
%% already running, which is fine. If epmd still isn't up afterwards,
%% net_kernel:start fails and go_online returns no_distribution.
ensure_epmd() ->
    case net_adm:names() of
        {ok, _} ->
            ok;
        {error, _} ->
            case chat_util:find_epmd(epmd_dirs()) of
                {ok, Exe} -> run_epmd(Exe);
                Error -> Error
            end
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
