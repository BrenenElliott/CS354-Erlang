%% wx GUI: login dialog, then the main chat window.
%%
%% This wx_object owns the wx environment. It starts chat_server with
%% itself as subscriber, so network events arrive in handle_info/2 as
%% {chat_server, Event}. It also owns the chat_store (history/unread).
-module(chat_gui).
-behaviour(wx_object).

-include_lib("wx/include/wx.hrl").

-export([start/0]).
-export([init/1, handle_event/2, handle_info/2, handle_call/3,
         handle_cast/2, terminate/2, code_change/3]).

-define(DEFAULT_COOKIE, "cs354chat").
-define(ID_CONNECT, 101).
-define(ID_REFRESH, 102).
-define(ID_SEND, 103).

-record(state, {frame, peer_list, history, input, connect_input,
                username,
                store,                %% chat_store
                peers = #{},          %% Node => #{name, online}
                order = [],           %% Nodes in list-box order
                selected}).           %% Node | undefined

%% {ok, Pid} | {error, cancelled}
start() ->
    case wx_object:start(?MODULE, [], []) of
        {error, _} = Error -> Error;
        Obj -> {ok, wx_object:get_pid(Obj)}
    end.

%%--------------------------------------------------------------------
%% wx_object callbacks

init([]) ->
    wx:new(),
    case login_or_existing_node() of
        {ok, Username} ->
            {ok, _} = chat_server:start_link(Username, self()),
            S = build_window(Username),
            chat_server:scan(),
            {S#state.frame, S};
        cancelled ->
            wx:destroy(),
            {stop, cancelled}
    end.

handle_event(#wx{event = #wxClose{}}, S) ->
    {stop, normal, S};
handle_event(#wx{id = ?ID_CONNECT}, S) ->
    {noreply, do_connect(S)};
handle_event(#wx{obj = Obj, event = #wxCommand{type = command_text_enter}},
             #state{connect_input = Obj} = S) ->
    {noreply, do_connect(S)};
handle_event(#wx{id = ?ID_REFRESH}, S) ->
    chat_server:scan(),
    status(S, "Scanned this computer for chat peers."),
    {noreply, S};
handle_event(#wx{id = ?ID_SEND}, S) ->
    {noreply, do_send(S)};
handle_event(#wx{event = #wxCommand{type = command_text_enter}}, S) ->
    {noreply, do_send(S)};
handle_event(#wx{event = #wxCommand{type = command_listbox_selected,
                                     commandInt = Index}}, S)
  when Index >= 0 ->
    {noreply, select(lists:nth(Index + 1, S#state.order), S)};
handle_event(_Ev, S) ->
    {noreply, S}.

handle_info({chat_server, {peer_up, Node, Name}}, S) ->
    status(S, Name ++ " is online."),
    Peers = (S#state.peers)#{Node => #{name => Name, online => true}},
    {noreply, refresh_peer_list(S#state{peers = Peers})};
handle_info({chat_server, {peer_down, Node}}, #state{peers = Peers} = S) ->
    case Peers of
        #{Node := #{name := Name} = P} ->
            status(S, Name ++ " went offline."),
            S1 = S#state{peers = Peers#{Node := P#{online := false}}},
            {noreply, refresh_peer_list(S1)};
        _ ->
            {noreply, S}
    end;
handle_info({chat_server, {message, Node, Msg}}, S) ->
    Store = chat_store:add_message(conv(Node), Msg, S#state.store),
    S1 = S#state{store = Store},
    case S#state.selected of
        Node ->
            append_line(S1, Msg),
            {noreply, S1#state{store = chat_store:mark_read(conv(Node), Store)}};
        _ ->
            {noreply, refresh_peer_list(S1)}
    end;
handle_info(_Msg, S) ->
    {noreply, S}.

handle_call(_Req, _From, S) -> {reply, ok, S}.
handle_cast(_Msg, S) -> {noreply, S}.
code_change(_Old, S, _Extra) -> {ok, S}.

terminate(_Reason, _S) ->
    wx:destroy(),
    ok.

%%--------------------------------------------------------------------
%% Login dialog

%% Started as `erl -sname alice -setcookie ...`? Then we are already
%% online: skip the dialog and use the node's name as the username.
login_or_existing_node() ->
    case is_alive() of
        true ->
            [Name, _Host] = string:split(atom_to_list(node()), "@"),
            {ok, Name};
        false ->
            login()
    end.

%% Loops until the user goes online or cancels: {ok, Username} | cancelled
login() ->
    D = wxDialog:new(wx:null(), ?wxID_ANY, "CS354 Chat - Sign in"),
    Top = wxBoxSizer:new(?wxVERTICAL),
    Label = fun(Text) -> wxStaticText:new(D, ?wxID_ANY, Text) end,
    Name = wxTextCtrl:new(D, ?wxID_ANY, [{size, {260, -1}}]),
    Cookie = wxTextCtrl:new(D, ?wxID_ANY, [{value, ?DEFAULT_COOKIE}]),
    Err = wxStaticText:new(D, ?wxID_ANY, ""),
    wxStaticText:setForegroundColour(Err, {200, 0, 0}),
    Flags = [{flag, ?wxEXPAND bor ?wxLEFT bor ?wxRIGHT bor ?wxTOP}, {border, 8}],
    wxSizer:add(Top, Label("Username (letters, digits, _ and -):"), Flags),
    wxSizer:add(Top, Name, Flags),
    wxSizer:add(Top, Label("Cookie (peers must use the same one):"), Flags),
    wxSizer:add(Top, Cookie, Flags),
    wxSizer:add(Top, Err, Flags),
    Buttons = wxDialog:createStdDialogButtonSizer(D, ?wxOK bor ?wxCANCEL),
    wxSizer:add(Top, Buttons, [{flag, ?wxEXPAND bor ?wxALL}, {border, 8}]),
    wxDialog:setSizerAndFit(D, Top),
    wxDialog:centre(D),
    wxWindow:setFocus(Name),
    Result = login_loop(D, Name, Cookie, Err),
    wxDialog:destroy(D),
    Result.

login_loop(D, NameCtrl, CookieCtrl, Err) ->
    case wxDialog:showModal(D) of
        ?wxID_OK ->
            Name = string:trim(wxTextCtrl:getValue(NameCtrl)),
            Cookie = string:trim(wxTextCtrl:getValue(CookieCtrl)),
            case try_login(Name, Cookie) of
                ok ->
                    {ok, Name};
                {error, Reason} ->
                    wxStaticText:setLabel(Err, login_error(Reason)),
                    wxDialog:fit(D),
                    login_loop(D, NameCtrl, CookieCtrl, Err)
            end;
        _ ->
            cancelled
    end.

try_login(_Name, "") -> {error, empty_cookie};
try_login(Name, Cookie) -> chat:go_online(Name, Cookie).

login_error(empty) -> "Please enter a username.";
login_error(too_long) -> "Usernames can be at most 32 characters.";
login_error(bad_chars) -> "Use only letters, digits, _ and -.";
login_error(name_taken) -> "That name is already in use on this computer.";
login_error(empty_cookie) -> "Please enter a cookie.";
login_error(no_epmd) -> "Could not find or start epmd (Erlang's name server).";
login_error(no_distribution) -> "Could not start networking (epmd failed?).".

%%--------------------------------------------------------------------
%% Main window

build_window(Username) ->
    Title = "CS354 Chat - " ++ atom_to_list(node()),
    F = wxFrame:new(wx:null(), ?wxID_ANY, Title, [{size, {720, 480}}]),
    P = wxPanel:new(F),

    %% Top row: [connect input] [Connect] [Refresh]
    ConnInput = wxTextCtrl:new(P, ?wxID_ANY, [{style, ?wxTE_PROCESS_ENTER}]),
    wxTextCtrl:setToolTip(ConnInput, "bob  or  bob@HOSTNAME"),
    ConnBtn = wxButton:new(P, ?ID_CONNECT, [{label, "Connect"}]),
    RefreshBtn = wxButton:new(P, ?ID_REFRESH, [{label, "Refresh"}]),
    TopRow = wxBoxSizer:new(?wxHORIZONTAL),
    wxSizer:add(TopRow, wxStaticText:new(P, ?wxID_ANY, "Peer:"),
                [{flag, ?wxALIGN_CENTER_VERTICAL bor ?wxRIGHT}, {border, 4}]),
    wxSizer:add(TopRow, ConnInput, [{proportion, 1}]),
    wxSizer:add(TopRow, ConnBtn, [{flag, ?wxLEFT}, {border, 4}]),
    wxSizer:add(TopRow, RefreshBtn, [{flag, ?wxLEFT}, {border, 4}]),

    %% Left: peer list. Right: history + input row.
    PeerList = wxListBox:new(P, ?wxID_ANY, [{size, {180, -1}}]),
    History = wxTextCtrl:new(P, ?wxID_ANY,
                             [{style, ?wxTE_MULTILINE bor ?wxTE_READONLY
                                      bor ?wxTE_RICH2}]),
    Input = wxTextCtrl:new(P, ?wxID_ANY, [{style, ?wxTE_PROCESS_ENTER}]),
    SendBtn = wxButton:new(P, ?ID_SEND, [{label, "Send"}]),
    InputRow = wxBoxSizer:new(?wxHORIZONTAL),
    wxSizer:add(InputRow, Input, [{proportion, 1}]),
    wxSizer:add(InputRow, SendBtn, [{flag, ?wxLEFT}, {border, 4}]),
    Right = wxBoxSizer:new(?wxVERTICAL),
    wxSizer:add(Right, History, [{proportion, 1}, {flag, ?wxEXPAND}]),
    wxSizer:add(Right, InputRow, [{flag, ?wxEXPAND bor ?wxTOP}, {border, 4}]),
    Body = wxBoxSizer:new(?wxHORIZONTAL),
    wxSizer:add(Body, PeerList, [{flag, ?wxEXPAND}]),
    wxSizer:add(Body, Right, [{proportion, 1},
                              {flag, ?wxEXPAND bor ?wxLEFT}, {border, 6}]),

    Main = wxBoxSizer:new(?wxVERTICAL),
    wxSizer:add(Main, TopRow, [{flag, ?wxEXPAND bor ?wxALL}, {border, 6}]),
    wxSizer:add(Main, Body, [{proportion, 1},
                             {flag, ?wxEXPAND bor ?wxLEFT bor ?wxRIGHT
                                    bor ?wxBOTTOM}, {border, 6}]),
    wxPanel:setSizer(P, Main),
    wxFrame:createStatusBar(F),

    wxFrame:connect(F, close_window),
    wxButton:connect(ConnBtn, command_button_clicked),
    wxButton:connect(RefreshBtn, command_button_clicked),
    wxButton:connect(SendBtn, command_button_clicked),
    wxTextCtrl:connect(ConnInput, command_text_enter),
    wxTextCtrl:connect(Input, command_text_enter),
    wxListBox:connect(PeerList, command_listbox_selected),

    wxFrame:show(F),
    S = #state{frame = F, peer_list = PeerList, history = History,
               input = Input, connect_input = ConnInput,
               username = Username, store = chat_store:new()},
    status(S, "Signed in as " ++ Username ++ ". Select a peer to chat."),
    S.

do_connect(#state{connect_input = Ctrl} = S) ->
    [_, Host] = string:split(atom_to_list(node()), "@"),
    case chat_util:parse_peer(wxTextCtrl:getValue(Ctrl), Host) of
        {ok, Node} when Node =:= node() ->
            status(S, "That's you!");
        {ok, Node} ->
            case chat_server:connect(Node) of
                ok ->
                    wxTextCtrl:clear(Ctrl),
                    status(S, "Connected to " ++ atom_to_list(Node)
                              ++ " - waiting for it to answer as a chat peer.");
                {error, unreachable} ->
                    status(S, "Could not reach " ++ atom_to_list(Node)
                              ++ " (wrong name, or a different cookie?).")
            end;
        {error, _} ->
            status(S, "Enter a peer like  bob  or  bob@HOSTNAME.")
    end,
    S.

do_send(#state{selected = undefined} = S) ->
    status(S, "Select a peer on the left first."),
    S;
do_send(#state{selected = Node, input = Input} = S) ->
    case string:trim(wxTextCtrl:getValue(Input)) of
        "" ->
            S;
        Text ->
            Msg = case chat_server:send(Node, Text) of
                      {ok, M} -> M;
                      {error, offline, M} ->
                          status(S, "Not delivered: that peer is offline."),
                          M
                  end,
            wxTextCtrl:clear(Input),
            append_line(S, Msg),
            S#state{store = chat_store:add_message(conv(Node), Msg,
                                                   S#state.store)}
    end.

select(Node, S) ->
    Store = chat_store:mark_read(conv(Node), S#state.store),
    S1 = S#state{selected = Node, store = Store},
    Lines = [chat_store:format_message(M) || M <- chat_store:history(conv(Node), Store)],
    wxTextCtrl:setValue(S1#state.history, lists:join("\n", Lines)),
    wxTextCtrl:showPosition(S1#state.history,
                            wxTextCtrl:getLastPosition(S1#state.history)),
    wxWindow:setFocus(S1#state.input),
    refresh_peer_list(S1).

append_line(#state{history = H}, Msg) ->
    Prefix = case wxTextCtrl:getLastPosition(H) of 0 -> ""; _ -> "\n" end,
    wxTextCtrl:appendText(H, Prefix ++ chat_store:format_message(Msg)).

%% Re-renders the peer list (sorted by name) and keeps the selection.
refresh_peer_list(#state{peer_list = LB, peers = Peers, store = Store} = S) ->
    Order = [N || {_, N} <- lists:sort([{maps:get(name, P), N}
                                         || {N, P} <- maps:to_list(Peers)])],
    Labels = [peer_label(N, maps:get(N, Peers), Store) || N <- Order],
    wxListBox:set(LB, Labels),
    case index_of(S#state.selected, Order) of
        0 -> ok;
        I -> wxListBox:setSelection(LB, I - 1)
    end,
    S#state{order = Order}.

peer_label(Node, #{name := Name, online := Online}, Store) ->
    Unread = case chat_store:unread(conv(Node), Store) of
                 0 -> "";
                 N -> " (" ++ integer_to_list(N) ++ ")"
             end,
    Offline = case Online of true -> ""; false -> " (offline)" end,
    Name ++ Unread ++ Offline.

index_of(X, L) -> index_of(X, L, 1).
index_of(_, [], _) -> 0;
index_of(X, [X | _], I) -> I;
index_of(X, [_ | T], I) -> index_of(X, T, I + 1).

conv(Node) -> {direct, Node}.

status(#state{frame = F}, Text) ->
    wxFrame:setStatusText(F, Text).
