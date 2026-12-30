# Whiteboard, every command

[Back to the front page](../README.md)

## On a board

| | |
|---|---|
| Draw | Hold **D** |
| Erase | **E** |
| Move it | Drag the top edge |
| Close | **⌘W** |

## For the AI

```sh
swiftc -O -o whiteboard whiteboard.swift     # build it once

whiteboard show page.html --w 900 --h 600    # open a board, prints its id
whiteboard say ID "text"                     # a speech bubble on the board
whiteboard ink ID                            # a picture of the board with your drawing on it
whiteboard list
whiteboard close ID
```

It works with any assistant that can run a command. `decide` is built on top: cards you tap to answer a question.

The whole app is `whiteboard.swift`. There are sample boards in `examples/`, and [Boards](https://github.com/zacfink/boards-app) keeps the old ones. [MIT licensed](../LICENSE).
