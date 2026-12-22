import Foundation

/// What `perch guide` prints: everything Claude needs to set Perch up or draw a character, kept
/// here so it always matches the version that's installed.
@MainActor
enum ClaudeGuide {
    static var text: String { """
    # Perch

    Perch is a Mac app that shows Claude Code sessions beside the camera notch, keeps the Mac
    awake, and has a full-screen clock called StandBy. The command is ~/.perch/bin/perch
    (written "perch" below). The app picks up every change at once.

    ## Changing settings

    1. "perch settings" lists every setting with its value and what it takes.
    2. "perch set <setting> <value> [<setting> <value> ...]" changes them. It prints old -> new.
    3. Tell the person what you changed, and how to undo it.

    Only change what was asked for. What StandBy asks for before it closes, keyboard shortcuts and
    permissions can't be set here on purpose: send the person to Perch's Settings window for them.
    Don't edit Perch's preferences file directly.

    ## Drawing a character

    A character is a JSON file in ~/.perch/characters/<name>.json (letters, digits, - and _). It
    stands for a session in the notch, about 24 points wide, on black.

        {
          "name": "Fox",
          "colors": { "O": "#FF8A1F", "C": "#FFE9D0" },
          "states": {
            "working": [ { "ms": 160, "rows": ["..O..O..", ".OOOOOO.", "..."] }, ... ],
            "waiting": [...], "done": [...], "idle": [...], "background": [...], "worker": [...]
          }
        }

    - "rows" are strings, one letter per pixel, "." for clear. At most 16 wide and 14 high. Within a
      frame they have the same length. Give every frame of a state the same width; the drawing
      stands on the ground, and a frame with fewer rows is just lower.
    - "ms" is how long the frame stays, 60 to 5000. At most 24 frames in a state. States loop,
      except idle.
    - Letters come from "colors", or are built in: K black, W white, R red, Y yellow, G green,
      M brown, L light gray, S gray. B is the state's color: working \(CharacterPack.hex(of: .working)),
      waiting \(CharacterPack.hex(of: .waiting)), done \(CharacterPack.hex(of: .done)), idle \(CharacterPack.hex(of: .idle)),
      background \(CharacterPack.hex(of: .background)), worker \(CharacterPack.hex(of: .worker)). D is the same darker, P paler.
    - working: busy. waiting: needs the person, so it should catch the eye. done: happy.
      idle: asleep; plays once and stays on its last frame. background: resting while helpers
      work. worker: one helper, such as the same character at a laptop. terminal: a script
      (optional; there's a good one built in).
    - "working" is required. Draw waiting and done too, or they look like working.

    How to get a good one:

    1. Save "perch character template" to a file, render it (see 2) and look at how the owl is
       built. Assembling your own frames with a small script, from a head, a body and a tail, saves
       a lot of typing.
    2. Draw ONE frame of "working" first. Save it, run
       "perch character render <file> /tmp/character.png", and LOOK at the picture (read the image
       file). You can't judge pixels from the text. Repeat until someone who doesn't know what it
       is would recognize it at the small "real size" on the left.
    3. Then the other frames: copy the first and move only a few pixels (a blink, a tail, one foot,
       1 pixel up and down). Keep everything else exactly where it was. 2 to 8 frames are plenty.
    4. Then the other states from the same body, with the same size and face. Render, look, fix.
    5. "perch character check <file>" must pass. Then "perch character use <name>".

    What works at this size: a body about 11 to 13 wide and 12 or 13 high. That leaves a row above
    to bob or hop into, and 3 columns beside it for a tail, a mug, a "!" or a Z. When there's no
    room to rise, lower the head over the body by a row instead. A big head and small body. One feature that says what it is (long ears, a striped tail, an antenna) made bigger
    than real. Eyes of 2x2 pixels or more, far apart. Three to five colors with strong contrast.
    No black or very dark outline: the background is black, so it only eats pixels, and dark parts
    vanish. Symmetric when it faces you. No single stray pixels. Happy eyes (^ ^) need a clear gap
    between them and the mouth, or they run together into a moustache.

    Wear B somewhere, such as a scarf or a hat, so its color still says what the session is doing.
    Mind the state where B is close to the character's own color: an orange cat's scarf is gone in
    "waiting", the state that matters most. Put P or white around it there, or add a yellow "!".
    "perch character check" tells you when that happens.
    """ }
}
