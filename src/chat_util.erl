%% Pure helpers: username validation, Connect-box parsing and finding epmd.
-module(chat_util).
-export([validate_username/1, parse_target/2, split_node/1, node_name/2,
         find_epmd/1]).

-define(MAX_NAME_LEN, 32).

%% A username becomes the node's short name, so it must be atom- and
%% node-name-safe.
validate_username("") ->
    {error, empty};
validate_username(Name) when length(Name) > ?MAX_NAME_LEN ->
    {error, too_long};
validate_username(Name) ->
    case lists:all(fun valid_char/1, Name) of
        true -> ok;
        false -> {error, bad_chars}
    end.

%% Turns what the user typed in the Connect box into a conversation key:
%% "bob" or "bob@host" -> {direct, Node} (a bare name is assumed to be on
%% LocalHost), "#general" -> {room, "general"}. Room names follow the
%% username rules.
parse_target(Input, LocalHost) ->
    case string:trim(Input) of
        [$# | Room] ->
            case validate_username(Room) of
                ok -> {ok, {room, Room}};
                {error, _} -> {error, bad_room}
            end;
        Trimmed ->
            parse_node(Trimmed, LocalHost)
    end.

parse_node(Input, LocalHost) ->
    case string:split(Input, "@", all) of
        [Name] -> make_node(Name, LocalHost);
        [Name, Host] -> make_node(Name, Host);
        _ -> {error, bad_peer}
    end.

make_node(Name, Host) ->
    case {validate_username(Name), valid_host(Host)} of
        {ok, true} -> {ok, {direct, node_name(Name, Host)}};
        _ -> {error, bad_peer}
    end.

%% 'bob@host' -> {"bob", "host"}
split_node(Node) ->
    [Name, Host] = string:split(atom_to_list(Node), "@"),
    {Name, Host}.

%% ("bob", "host") -> 'bob@host'
node_name(Name, Host) ->
    list_to_atom(Name ++ "@" ++ Host).

%% Returns the path of the first epmd executable found in Dirs, in order.
find_epmd([]) ->
    {error, no_epmd};
find_epmd([Dir | Rest]) ->
    case os:find_executable("epmd", Dir) of
        false -> find_epmd(Rest);
        Path -> {ok, Path}
    end.

valid_host("") -> false;
valid_host(Host) -> lists:all(fun(C) -> valid_char(C) orelse C =:= $. end, Host).

valid_char(C) when C >= $a, C =< $z -> true;
valid_char(C) when C >= $A, C =< $Z -> true;
valid_char(C) when C >= $0, C =< $9 -> true;
valid_char($_) -> true;
valid_char($-) -> true;
valid_char(_) -> false.
