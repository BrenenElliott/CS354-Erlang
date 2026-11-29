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
%%   ok | {error, empty | too_long | bad_chars | name_taken | no_distribution}
go_online(Username, Cookie) ->
    case chat_util:validate_username(Username) of
        ok -> start_distribution(Username, Cookie);
        Error -> Error
    end.

start_distribution(Username, Cookie) ->
    ok = ensure_epmd(),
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

%% epmd is not normally on PATH (only erl/erlc are), so run the one that
%% ships inside this Erlang install. "-daemon" returns at once; it exits
%% non-zero if an epmd is already running, which is fine.
ensure_epmd() ->
    case net_adm:names() of
        {ok, _} ->
            ok;
        {error, _} ->
            Bin = filename:join([code:root_dir(),
                                 "erts-" ++ erlang:system_info(version), "bin"]),
            Exe = os:find_executable("epmd", Bin),
            Port = open_port({spawn_executable, Exe},
                             [{args, ["-daemon"]}, exit_status]),
            receive {Port, {exit_status, _}} -> ok after 5000 -> ok end
    end.
