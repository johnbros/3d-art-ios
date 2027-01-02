# 3D Art for iPhone

A native app for making 3D art with your fingers: drawing, sculpting, painting, building
scenes, and animating, with work that moves to and from Blender. It is designed for the
iPhone 18 Pro, and everything in it works offline.

You can build things from shapes, draw in the air, sculpt with detail where you need it, paint,
lay out scenes and light them, make things move, sort everything into projects, and send a 3D
model, a picture or a video. Work saves itself as you go. [docs/DESIGN.md](docs/DESIGN.md) describes the whole
app and the reasons behind it. So far it has run only in the simulator, and
[docs/TRY-ON-A-PHONE.md](docs/TRY-ON-A-PHONE.md) lists what a real phone still has to show.

## Run it on your phone

You need Xcode 27 and an iPhone on iOS 27.

1. Copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` and put your Apple team
   ID in it. Git ignores that file. (Picking a team in Xcode's Signing tab also works, but
   writes the ID into the project file.)
2. Open `Art3D.xcodeproj`, choose your iPhone, and press Run.

Run builds the optimized version on purpose, because sculpting in an unoptimized build feels
many times slower. To step through code, set Run to Debug in the scheme.

If Xcode says the Metal toolchain is missing, let it download it, or run
`xcodebuild -downloadComponent MetalToolchain`.

## Controls

| To do this | Do that |
| --- | --- |
| Sculpt | Drag on the model |
| Turn the model | Drag beside it, or drag the View dial |
| Slide and zoom | Two fingers |
| Move in on a spot | Double tap it |
| See the whole model | Double tap beside it |
| Get the usual view back | Tap the View dial |
| Look straight from the front, side or top | In a scene, the buttons above the tools. Anywhere, More, Look from. Once more brings everything into view |
| Undo, redo | Two-finger tap, three-finger tap, or the buttons |
| Brush size | Drag the Size dial up or down |
| Brush strength | Drag the Size dial sideways |
| Add or dig | Tap the Size dial |
| Make finer marks | Pinch closer. The clay gets finer where you work. |
| Smooth out stretched clay | Detail, Even out the clay |
| Keep brushes off a part, or hide it | Protect |
| Hide a whole shape | Shapes, then More, Hide this shape |
| Add a shape, or something you made | Shapes, then Add |
| Start a room, with a floor and two walls | Shapes, then Add, Room |
| Put a ceiling on the walls there are | Shapes, then Add, Ceiling |
| Arch a ceiling, or bend any shape | Bend, then pull the arrow, or tap Low arch or Half circle. Other way turns it. A tip offers to fill the gap over an end wall |
| Move, turn or size a shape | Pick the tool, then drag the shape or a handle. Pulling a side moves only that side |
| Put a shape exactly on, under or level with another | Shapes, Move, with Stick on. It clicks into line, and a yellow outline shows with what |
| Move a shape nearer or farther in a straight view | Drag the slanting arrow: down is nearer |
| Color a shape | Color |
| Stop a shape from being moved by accident | More, Keep this shape still |
| Make touching shapes one piece of clay | Join |
| Draw a line in the air or on a shape | Draw, then drag |
| Push the last line or pull nearer or farther | Slide the Nearer / Farther wheel, during or after it |
| Push or pull one spot of clay | Sculpt, Grab, tap the spot, then slide the wheel |
| Choose how far away the next line goes | Draw, Next line, then slide the wheel. A sheet shows where |
| Make a line straight | Rest at the end before lifting |
| Turn an outline into a solid | Draw, Puff, then draw all the way around |
| Keep lines on a flat sheet | Draw, Paper |
| Turn lines into clay | Make clay |
| Paint | Paint, then drag. Tap for a dot |
| Make it shiny, metal or glass | Color, then the finish at the bottom |
| Blend two colors | Paint, Soften, then rub where they meet |
| Use a color again that is already there | Paint, Pick, then touch it |
| Choose the time of day | Scene, Sky |
| Move the sun | Scene, then drag the Sun dial |
| Hang up a lamp | Scene, Lamp, then drag it |
| Keep an angle you like | Scene, Keep view |
| Make a finished picture | Scene, Picture |
| Make something move | Animate, then Ready-made, or pick a time and move the shape |
| Make it bend | Animate, Bones, then drag along the body and each limb |
| Pose it | Animate, Bend, then drag the dot at the end of a bone |
| Start a new piece or scene, or a project | My art |
| Put a piece in a project or folder | My art, touch and hold it, Move to. A new one from Blender or a friend asks when you open it |
| Send a model, a picture, or a video of it turning | Send |

The app teaches these one at a time the first time you open it. To see that again, choose
Show me how in the More menu.

While you sculpt, a bubble above your finger shows what the finger covers.

## Blender

Send, Edit in Blender lists the three steps: put the add-on in Blender (it comes inside the app), send a
piece, and bring it back. In Blender the add-on adds 3D Art piece to File, Import and to File,
Export, and a 3D Art tab beside the 3D view. Sending a piece again updates the shapes already
there and keeps their modifiers, rigs and weights. Made for Blender 4.2 and later, and tested on
5.3.

## What is where

- `docs/TRY-ON-A-PHONE.md`: what still needs a real phone to judge.
- `Packages/ArtCore`: the shared 3D core. No Apple frameworks, so its tests run anywhere:
  `swift test --package-path Packages/ArtCore`. To time it:
  `swift run -c release --package-path Packages/ArtCore ArtBench`.
- `Blender`: the add-on, and tests that run it in real Blender.
- `App`: the screen, the controls, and the Metal renderer.
- `UITests`: uses the app like a finger would, in the simulator, and keeps pictures.
