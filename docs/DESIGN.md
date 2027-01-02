# Design

A full 3D art tool for the iPhone, for people who may not be artists. It is designed for the
iPhone 18 Pro: a 6.3-inch screen, fingers only, held in one or two hands.

It has six parts, and all of them are the goal. The build order below decides what comes
first, not what gets left out.

| Part | What it does |
| --- | --- |
| Draw | Sketch in 2D, in 3D space, or on a surface |
| Sculpt | Start from simple shapes, then work in down to faces and hands |
| Paint | Put color and materials on the model, glass included |
| Scenes | Arrange many objects, lights and cameras, and make finished pictures |
| Animate | Move objects over time, then skeletons and posing |
| Share | Work with Blender in both directions, and send models in Messages |

**It works offline, always.** Every feature has to work with no connection: sculpting,
painting, animating, saving, making pictures, and reading and writing files. There are no
accounts, no downloads before a feature works, and nothing kept only online. The one thing
that may need a connection is the act of sending something out, such as through Messages, and
that is the system's job, not the app's. A feature that can't meet this doesn't go in.

Words used here: a **mesh** is a surface made of points joined into faces. A **chunk** is a
few hundred neighboring faces. A **dab** is one press of a brush; a stroke is a row of them.

## The shared core

Everything above sits on one Swift package, `Packages/ArtCore`. It uses no Apple frameworks
beyond Foundation and Dispatch, so its tests run on Linux in seconds, and the whole path from
a finger moving to clay changing is tested without a phone.

```
fingers ──> TouchInterpreter ──> SculptSession ──> ArtDocument ──> ArtStore (disk)
                                   │    │             │
                              OrbitCamera  SculptStroke   Scene, SculptMesh, undo
                                   │
                              Renderer (Metal, in the app)
```

### Language: Swift

One language from the button to the inner loop means one debugger and no glue. Swift's
unsafe buffers give C-like loops where it matters, and the timings below bear that out. C++ would
mainly help if an existing C++ library became central, and Swift can call C++ then. Rust
would help if the core had to run inside a Rust program, but other programs meet this app
through files. This would be reopened if a loop that matters stays too slow on the phone after
it has been spread over several cores.

### Mesh: two forms of the same thing

`Mesh` is the saved form: faces with any number of sides, and on every point its color,
roughness, metal, clearness and mask. Point order never changes unless the topology does, so
a file that goes out and comes back can be matched point by point.

`SculptMesh` is the live form. Faces are grouped into chunks by position, and points are
renumbered so that each chunk owns one unbroken run. That one decision pays three times:

- **Finding** the points under a brush skips every chunk the brush doesn't reach.
- **Undo** copies only the chunks a stroke touched.
- **Drawing** sends only changed chunks to the graphics chip.

It can always give back the saved form exactly. A test checks that.

A new kind of thing per point is one more list, and one more named block in the file, so nothing
already saved has to change.

### Scene

`Scene` is a flat list of objects. Each has an ID it keeps for life, a name, a parent, a
transform, and its content: a mesh, a drawing, a light, a camera, or a group. Every kind was in
the file format from the first stage, before any of them had a screen, so files from then still open.

### Mirror

Every object has one switch: left and right stay alike. An object standing in the middle is
its own twin, and brushes work on both its sides. Move it off the middle and a live twin
appears on the other side, drawn from the same mesh, so one arm is two arms. There is nothing
to keep in step, because there is only one. A scene with a floor starts with mirror off, since
rooms are not the same on both sides.

### Joining

Shapes overlap until they are joined. Joining turns each shape into a field (how far is the
surface, and is this inside?), combines the fields, and draws a fresh skin of even four-sided
faces where the result crosses zero. Parts hidden inside are gone, so a brush can cross the
seam. Six parts take about half a second on a 4-core Linux machine. Evening out a
single shape is the same step.

### Pulling, and how near or far

Glass has no depth, so a finger that drags clay down says nothing about whether it should also come
closer. **Grab** moves along a pane that stands straight up through the spot it took hold of, so down
on the screen is down for the clay however the view is tilted. Seen from high above, the pane lies
flat. What is held slides over clay that bulges out in front of the pane, because going through it
would press a dent. On a long slide it pushes along what lies ahead, or the skin would fold.

Two things make the depth visible and adjustable:

- **From the side:** while the finger is down, a round window at the top shows the same thing from
  the viewer's right, with near on the left and far on the right. It keeps away from the finger.
- **Nearer and Farther:** a wheel above the tools. The other thumb can turn it during a pull. After
  the finger lifts it goes on moving the last pull, as part of the same undo step, so one finger is
  enough. A tap with Grab chooses a spot without moving it, which the wheel then pushes or pulls.

Turning the view during a pull leaves the clay where it is, and from there the finger moves it along
a pane that faces the new view.

### Detail where it is needed

A brush is as fine as its size on screen, so moving closer makes finer marks, and the clay has to
keep up. Where triangles under a brush are too long for it, they are cut in two until they are
about a seventh of the brush's radius, and edges are turned where that makes rounder triangles.
New points follow the curve between the old ones, so a smooth form stays smooth, and they take
the color, surface and protection of the two points they sit between. Grab does it once at the
end, where it stretched the clay.

Added points and triangles always go at the end of the lists, in chunks of their own. Nothing
else moves, so the cost depends on the brush and not on the model, and undo only has to cut the
end off and put back the few triangles that were split. Faces nobody touched stay four-sided in
the saved file.

This is on by default and can be turned off. **Even out** rebuilds a shape with evenly spread
points after a lot of pulling. Where something was carved finer than that, the new surface is cut
finer too and laid back onto the old one, so the marks stay. Joining does the same, and lets go of
the old surface bit by bit near a seam, where the shapes flow together.

A shape stretched more one way than another would stretch every mark too. The first mark on it
moves the stretch into its points, as part of the same undo step.

**Protect** covers an area so that brushes leave it alone. What is covered can be hidden to get at
what is behind it. Whole shapes can be hidden as well.

### Color

Color lives on the points, so sculpting carries it along and joining keeps it. With each color
goes one of five finishes, clay, satin, shiny, metal or glass, which are names anyone knows for what
other programs split into several sliders.

Paint has a brush, Soften for blending, Fill for a whole shape, and Pick for taking a color from
the art. A brush is as fine as the points under it, so painting adds points where a mark needs
them, the same way sculpting does. That costs more points than a picture wrapped around the shape
would, and it saves ever having to think about how a picture is wrapped.

Viewers don't agree on how to show colors on points. So a sent model that is painted carries a
picture made on the spot: every face gets its own small place in it. A model with only plain
colors is sent as plain surfaces, which are smaller and sharper.

### Drawing

Draw is its own mode, where one finger draws wherever it lands. What is under it decides how near or
far the line is, and a word at the top says which:

- **On a shape,** a line follows its surface. Where it goes over the edge it goes on through the air,
  until it gets to something nearer.
- **On the floor of a scene,** what is drawn stands up on its lowest point, wherever it was begun. Only
  something flatter than a circle lying there would look is taken to lie: a path, a puddle, a log.
- **Beside something drawn in the air,** it goes on at the same depth. What is drawn in a row from one
  place is one figure. When a body is drawn under a head, the head comes nearer, looking the same, so
  that all of it stands where the feet are.
- **In empty space** it stays as far away as the last line, on an upright pane like the one Grab uses,
  and goes over whatever sticks out of that pane. Otherwise it would vanish inside things.

None of this changes what the picture looks like from where it was drawn. An end that touches another
line meets it in depth as well.

The Nearer and Farther wheel moves the last line, or, told so, only where the next one goes. Then a
wide see-through sheet and the picture from the side stay up until something is drawn, because there is
nothing else to see it by, and a note says so if the sheet is behind things. Setting it turns
**Stick** off, and lines then stay at that depth whatever they touch. During a line the
other thumb can take it away from the viewer or closer, which draws in all three directions at once. A
flat sheet of paper can be put out to keep every line in one plane, like tracing paper. The View dial
turns things while a pen is out, because the finger is busy.

A line is saved as the points it was drawn through, with a thickness, and shown as a solid made
from them. So it can be recolored or rubbed out line by line, and it goes to Blender and
Messages like any other shape. Everything drawn in a row is one sketch. Sculpting a sketch turns
it into clay, which is also what **Make clay** does, rebuilding crossing lines as one skin the way
joining does.

Hands shake, so lines are smoothed as they are drawn. Resting at the end makes the line
straight, and ending near the start closes it. **Puff** takes an outline and fills it like a
balloon, which is the quickest way from a drawing to a form: the height at each place comes from
solving for an even pressure inside the outline, so thin parts stay thin.

### Scenes, and using one piece in another

A piece is either a thing or a place. A place has a floor: shapes arrive standing on it, slide
along it, rest on each other, and keep their feet down when turned or sized.

Add has a **Room** in a place: a floor and two walls, as three ordinary shapes that are kept
still. A finger that lands on something kept still turns the view, so furniture can be moved
about without pulling a wall along, and a tap on a wall offers to let it move. Things slid up to
a wall stop there. With Stick off they go anywhere, through walls too.

A finger on glass can't say how near or far it means. So a shape that stands on something is
carried by what is under the finger, and any other shape, such as a ceiling or a shelf in the air,
slides in an upright plane and keeps its depth. Seen from high up it is the height that stays. While
Stick is on, a shape clicks into line with others: on top, right under, up against, level with, or
in the middle of them. Words and a yellow outline say which.

**Front, Side and Top** look straight at a place with no perspective, so what is in line looks in
line whatever its depth. The direction that can't be seen there still has an arrow, drawn slanting
the way a third direction is drawn on paper.

**Ceiling**, also in Add, lays a slab on the walls that are there, level with their outsides.
**Bend** bows any shape between its two ends. The ends stay where they are and the middle goes out,
because that is what an arch on two walls does, and it never has to be fitted again. Something flat
keeps its ends level with the wall tops and flush with their outsides, and something thick bends like
a pipe. How it was bowed is kept with the shape, so an arch can be made higher, lower or flat again
later, with whatever was sculpted on it since. An arch over an end wall leaves a gap, and a tip offers
to fill it. From then on that wall follows the arch. It is the same
wall, drawn up at the top, and how it was drawn up is kept too, so a flat ceiling gives back the
very wall there was.

A place has a sun that stays put and throws soft shadows, because without them nobody can tell
what stands where. A form on its own has light that follows the viewer, and no shadows, so it
always reads the same way while it is sculpted.

Scene is the mode for light and pictures. **Sky** is a time of day, which sets the sun, the sky
and the ground together so that they always fit, and a dial moves the sun. Up to four lamps can be
hung anywhere; they look like small bulbs while they are being placed, and never in a picture.
**Keep view** keeps angles worth coming back to. **Picture** adds up about a hundred quick ones, each
with the light and the view moved by a hair, which gives soft shadows, light from the whole sky
and clean edges with the same drawing code as the screen. Following light as it bounces would
look better still, but the time it takes on a phone is unknown until one has tried it.

Any piece can be put in any other, whichever project it is in. It arrives as a **copy that
remembers its original**, not as a live link. When the original changes, picking the copy
offers an Update button, which swaps in the new version where the copy stands. The reasons:

- A finished scene never changes without its maker knowing.
- Every piece is complete in itself, so saving, sending, undo and Blender need nothing else.
- Moving, renaming or deleting the original can't break a scene. Originals are found by ID.

The cost is that several scenes have to be updated one by one. A copy arrives as one object,
however many parts the original has.

### Making things move

Animate has a strip of time over its tools. A shape is posed by moving, turning, sizing or
bending it, and each pose becomes a dot on the strip at the moment that shows. In between, it
goes smoothly from one to the next without swinging past them. One pose holds everything about a
shape at that moment, because separate strips for place, turn and every bone are what make
animation programs hard to start with. **Ready-made** has a spin, a hop, a sway and a float,
which are ordinary poses afterwards.

The shape itself never changes over time. Other modes show it as it was made, standing where its
motion begins, and moving it there moves its whole way. Scene shows the moment that was chosen
in Animate, so a posed creature can be lit and pictured.

**Bones** are drawn with a finger: along the body, then out along each limb from the dot at its
end. They go through the middle of the shape by themselves, and on a mirrored shape the other
side gets the same. Each point follows the bones that are nearest through the inside of the
shape, measured cell by cell, so a hand resting on a hip doesn't stick to it. How thick the shape
is around a bone counts too: a belly goes with the thick body and not with the leg beside it. Nobody paints
weights, and since they can be worked out again at any time they aren't saved. To bend, drag the
dot at the end of a bone. Its neighbor comes along the way an upper arm follows a pulled hand.

Bones move one body, so a figure made of several shapes is first put together as it is, after
asking. Models are sent with their motion and bones in USD's own form, which Apple's viewer and
Blender play, and the video plays the motion while it turns.

### Projects

Projects hold pieces and folders, all inside the app. Nobody has to use them: a piece can sit
outside any project. Each piece carries its own card saying where it belongs, and only the
list of names is shared, so damage to that list costs some sorting and never any art. Deleted
pieces can be brought back for 30 days, along with the folders they were in.

A piece that arrives from Blender or from someone else asks where it goes, starting beside the
piece that is open, and a new project or folder can be made right there. A piece that started on
this phone isn't asked about: it goes back into the one it came from.

### Undo

Every change goes through `ArtDocument`. Making a change returns the change that takes it
back, so undo and redo are the same code. Strokes keep chunks, small edits keep a copy of the
scene list, and a remade mesh keeps the old one. Undo holds up to 384 MB, then forgets the
oldest change, and lets go of more when the phone runs short of memory.

### File format

A folder: `index.json` with a version number, and one file per mesh made of named, checksummed
blocks. A save writes new mesh files, waits until they have really reached the disk, swaps the
index in one step, then removes files no longer mentioned, so being interrupted leaves the old version or
the new one. The version before is kept too, and opens by itself if a battery that ran out left
the last one damaged. A piece that can't be opened either way is reported and
set aside, not deleted. When a save fails, as on a full phone, the screen says so until one works.

Nobody has to save. It happens in the first short pause after a change, after ten seconds at
most when there is no pause, and when the app is put away. A file from a later version of the app is refused
rather than half read.

### Touch

One interpreter for every mode, so gestures mean the same thing everywhere: one finger on the
model works on it, one finger beside it turns it, two fingers move the view. A touch is not
treated as a stroke until it moves a few points or rests for a moment, which keeps the first
finger of a pinch from leaving a mark.

### Renderer: Metal

RealityKit would be quicker to begin with. Metal is the choice because sculpting needs to
update a few chunks of a large mesh in place many times a second, because the bubble needs the same
scene drawn twice with different views, and because glass will need its own drawing order.
Three copies of the points rotate so the phone never changes points that are being drawn. The
picture stops being drawn when nothing moves, to save heat and battery.

It uses the established Metal API, not Metal 4, so the same code runs in the simulator, where
Apple offers only an older feature set.

## Controls for a phone

- **Under the thumbs:** brushes, undo, and two dials along the bottom. Things used now and
  then are at the top.
- **The Size dial:** drag up or down for size and sideways for strength, with the brush
  shown at its real size. One control replaces two sliders.
- **The View dial:** turns the model one way at a time, sideways or up and down, and a tap brings
  back the usual view. Turning stops short of straight above, where going sideways would only spin
  the picture. It works even when the model fills the screen, and while the other
  thumb is holding a brush down.
- **Seeing past the finger:** a bubble above the finger shows the covered area, closer. The
  other option lifts the brush above the finger.
- **Zoom sets the detail:** a brush keeps its size on screen, so moving in makes it finer.
- **Help for shaky hands:** strokes are steadied and gentle, and repeating one deepens it.
- **Mirror starts on,** because faces, creatures and most props are the same on both sides.

- **Learn by doing:** every control has its name on it. The first time, six short lessons
  appear one at a time, and each ends when the person does the thing. A short line confirms
  what a button just did. New modes add their own lessons rather than a manual.

Later modes swap the brush row and keep everything else where it is.

## How each part sits on the core

| Part | Already in the core | Still to come |
| --- | --- | --- |
| Draw | Lines in the air, on shapes and on a flat sheet, as solids; puffed outlines; erasing | Moving single lines, several sheets, line styles |
| Sculpt | Seven brushes, mirror, detail under the brush, evening out, joining, protecting and hiding | Stepping between coarse and fine, more brushes |
| Paint | A brush, soften, fill, pick, five finishes, glass | Patterns, pictures to paint with, a palette of one's own |
| Scenes | A floor, rooms, ceilings and arches, skies, a sun, lamps, soft shadows, kept views, finished pictures | Openings in walls, pointed arches, seeing past a wall that is in the way, bounced light, blur with distance, haze |
| Animate | Poses over time, ready-made moves, bones with automatic weights, pulling a limb, sending all of it | Copying a pose to another moment, several motions in one piece, adjusting weights by hand |
| Share | Lasting IDs, stable point order, USDZ models, pictures, a video of it turning, Blender and back | Stickers |

**USD files** are written by the core as text, which the standard USD tools can check without a
phone. Apple's USDKit, part of iOS 27, turns the text into USD's compact form, and the core
packages that as USDZ, the kind Messages can open.

**Blender** needs a small add-on as well as a file, because importing a file makes new objects
next to the old ones. The add-on finds each object by its ID and replaces its mesh in place,
so modifiers and rigs set up there stay. The add-on comes inside the app, which can send it to
a computer, and files can go by AirDrop or cable, so none of this needs the internet.

The file, `.art3d`, is the app's own: a zip with the meshes exactly as the app stores them and
a short list that says what was sent. USD can carry a model one way, but not the IDs, the
exact numbers and the record of what was sent, and those are what make the way back safe.

Every version of a shape, and of its place, has a name of its own and lists the versions it was
made from. A version may be replaced only by one that was made from it. So a change on one side
simply comes across, on the first trip and on the tenth, and it doesn't matter if files cross, get
lost, or are opened late. A change on both sides is a question, with keeping both as the answer
unless someone chooses otherwise, and the whole merge is one step to undo. In Blender, where
there is no good place to ask, the phone's version comes in and Blender's is kept beside it,
hidden. A shape deleted on the phone is hidden in Blender, not deleted, because it may carry work
only Blender has. The same goes for shape keys and UV maps when the phone gives a shape new faces.

The add-on is a plain add-on file, not one of Blender's newer extensions, because an extension
has to state a license and none is chosen yet.

## Build order

Each stage is something to use, and keeps the code of the one before.

1. **One form under a finger.** *(done)* The core, the camera, undo, saving, six
   brushes.
2. **Shapes and sending.** *(done)* Several objects, moving, turning and joining
   them, a floor to lay scenes out on, projects, and sending a model in Messages.
3. **Blender and back.** *(done)* Early, because IDs and files have to be right before there is real
   work to lose.
4. **Draw.** *(done)* Sketches, lines in space, lines on surfaces.
5. **Sculpt in full.** *(done)* Detail only where it is needed, remeshing, masks, hiding parts.
6. **Paint.** *(done)* Color and five finishes on the points themselves.
7. **Scenes.** *(done)* Lights, shadows, cameras, finished pictures, glass.
8. **Animate.** *(done)* Objects first, then skeletons and posing.

Basic sculpting is first, ahead of arranging shapes, because its speed and feel are the
biggest risks. If a finger on a phone can't shape a form well, much of this design changes,
and that is best learned now.

## The hardest parts, and how each is tested early

### 1. Staying fast while sculpting

The work for a dab should depend on the points under the brush, not on the size of the model.
`ArtBench` measures it. On a 4-core x86 Linux machine, optimized build, mirror on:

| Triangles | Points under the brush | Four dabs and one shading update |
| --- | --- | --- |
| 196,608 | 566 | 0.7 ms |
| 786,432 | 2,264 | 1.8 ms |
| 786,432 | 20,124 | 7.8 ms |
| 3,145,728 | 9,054 | 4.6 ms |
| 3,145,728 | 80,461 | 29.8 ms |

At 120 frames a second a frame lasts 8.3 ms. Only a wide brush on a very dense model goes
over that. Each frame has a budget for dabs, and what is left waits for the next one, so the
picture keeps moving and the stroke catches up. Finding points, bounds and shading already
use several cores. Moving the points is next if the phone needs it. Every pull request also
runs these timings on GitHub's Mac runners.

**On the phone:** turn on Show speed, which gives frame rate, work per frame, drawing time
and how warm the phone is. Nothing here has been measured on a phone yet, so the two-million
triangle limit is a cautious guess.

### 2. Precision with a fingertip

**Test:** carve an eye on the ball, with the bubble and then with the raised brush, and see
which one gives control. Only a person holding a phone can answer this.

### 3. Adding detail without losing what is attached

New points have to inherit color, protection and later bone weights. Each kind of data has a
rule. Splitting blends it from the two or four points around. Joining and evening out take it
from the nearest place on the old surface. Tests check every way of adding points: no holes, no
double edges, nothing lost on undo and redo, and a ball that is still a ball.

### 4. Blender and back without losing edits

**Tested:** `Blender/tests/round_trip.py` runs real Blender without its window on every pull
request. It sends a piece through, edits, moves, copies, deletes and hides things, and checks
that IDs, points, colors, modifiers, weights and shape keys come through. Another test takes a
piece made in the app, puts a hat on it in Blender, and opens it in the app again.

### 5. Skeletons on sculpted models

The usual advice is to make a clean, coarse mesh first. That turned out not to be needed for
posing: with weights that spread evenly through the inside, a dense sculpt bends well, and the
graphics chip can move every point. **Tested:** the weights of two limbs that touch stay apart, a
bent bone takes its own part along and leaves the rest, and the sent file puts a bent point in
the same place as the app does. A leg lifted all the way leaves the back where it was and tears
nothing, and light falls on a bent shape as it would on one made that way: where one bone gives way to
the next the surface is stretched as well as turned, so each point keeps which way its weights grow.

## Open questions

- **Does a drawn line stay a line, or become solid?** The suggestion is both: always keep the
  line and its thickness, show it as a solid tube, and turn it into a mesh only when asked. The
  data is stored that way now, and either answer still fits.
- **Who is it for first:** its maker, or other people from the start? That decides how soon
  lessons and a gallery of pieces matter.
- **License:** none chosen yet.
