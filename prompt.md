# Introduction

"Sink the Navy" is a turn based game for 2-8 players somewhat similar to the
classic battleship game.  The game is played on a 14x14 shared grid with
columns labeled A-N and rows numbers 1-14.  Prior to play begin, each player
places battleships (5 cells), cruisers (4 cells), destroyers (3 cells) and
submarines (2 cells) on the board.  In turn, then each player may place 4 shots
into this shared grid (later turns may have less shots per details below).
Play proceeds by turn with "shot" ship cells being reported to the other
players by count and ship type -- no placement details are given about which
shots were the hits.

# Ship Placement

Each player must place the four ships as straight lines -- in a row, in a
colum, or diagonal.

- "battleship" signified by a small B in each cell - 5 cells
- "cruiser" signified by a small C in each cell - 4 cells
- "destroyer" signified by a small D in each cell - 3 cells
- "submarine" / "sub" signified by a small S in each cell - 2 cells

Every player must indicate that their ships are placed before the game may
begin.

A ship is hit when one of the cells is shot by a player (including possibly a
shot on their own ship) and it is sunk when all of the cells of that ship type
for a player are hit.

# Turn

Turns are played in a fixed rotation player by player and labeled by turn index
1, 2, 3....  Player 1 shoots "1" shot(s), player 2 shoots "2" shot(s), ...
player n shoots "n" shot(s) and then back to player 1 for "n+1" shots.

A player calls out 1-4 shots based on how many of their ship remain unsunk.  A
ship is unsunk so long as any of its cells has not been shot in a preceding
turn.  So each player begins the game with 4 shots but after ship(s) have been
sunk will have 3, 2, 1 shots per turn.

# End of Game

A player is eliminated when all of their ships have been sunk.  They are
removed from the turn rotation and remaining players continue.  A player is
declared the winner when all other players have been eliminated.  It is
possible to have a tie game in which a player may need to hit their own sink
their own ship to eliminated the remaining player(s).  In that case, players
remaining to that final turn are all tied as winners.

# Paper version

See https://sink-the-navy.kiwistrawberry.us/assets/sink-the-navy.pdf for a
paper version of this game.  The goal here is to make a fully electronic
version.

# Technical goals

Each client shall connect from their browser to the central server.  Any player
can elect to start a new game and players can join that game with some sort of
join code communicated offline.  A player shall specify their name to join.

Once a player joins, they must then place their ships.  However, that placement
should not be sent to the server.  They should declare their placement complete
by sending a hash of their board which can be verified after the game but from
which it is cryptographically implausible to decipher their ship placement.  In
this way, only the client can confirm a hit and it is impossible for a
compromised server to enable other player cheating.

# Stack

Write a Dockerfile containing both a backend server and a static compiled
html/JS browser client.  This shall result in a single image but the backend
and frontend divide shall be kept clear and the API format between them shall
be clear.

Write the back-end in Zig and place any server required storage in the file
system (JSON files or SQLITE as required).  The client can use any reasonable
framework.

# Game loop

After all players declare their ship placement, a player order can be selected
at random and then fixed for the remainder of the game.

Each turn proceeds as:

1)  place the shots (as determined by unsunk ships to that turn)
2)  each client declares the hits
3)  record the new hits on the players navy card

# UI 

There should be a basic game lobby served from the docker server HTTP root.
Joining a game should join to that game code as a slug in the game URL.

The primary game interface should be the clickable 14x14 grid.  There should be
an indication of the current game status:  placing ships, awaiting turn of a
specified player, or completed with winner(s).

Below this grid each player navy card should show:

  <name>
  --------
  B _  B _  B _  B _  B _
  C _  C _  C _  C _
  D _  D _  D _
  S _  S _

Possibly ship placement should be click & drag in a direction or a tap/tap for
the 2 ends of a ship.

Shot placement should be a click/tap for each shot.

At the completion of all the shots for a turn, the server will receive all the
hit declarations and distribute to each client.  The client will then update
the navy cards highlighting hits on the most recent turn.

# Convenience features

Clicking/tapping a shot cell should highlight all the other shots of that same
number.  Similarly clicking/tapping a shot number in the navy card should
highlight the shots of that number on the grid.

