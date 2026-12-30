![A whiteboard explaining how neurons share the work of hearing a high note, with a slider](docs/app.png)

# Whiteboard

**Beta:** most features are in. If you find a bug, open an issue.

Your AI draws in a window on your screen. You draw back, and it can see what you drew.

- Hold **D** to draw, press **E** to erase.
- Boards can have sliders, buttons and boxes to type in.
- Works with any AI assistant that can run a command.

**[Download for Mac](https://github.com/zacfink/apps/releases/latest/download/Whiteboard.zip)** (Apple silicon or Intel, macOS 13 or later)

Drag it to Applications and open it. The first time, macOS blocks it: go to **System Settings › Privacy & Security** and press **Open Anyway**.

Or build only the command:

```sh
swiftc -O -o whiteboard whiteboard.swift
./whiteboard show package/welcome.html
```

[Every command](docs/details.md) · [MIT licensed](LICENSE)
