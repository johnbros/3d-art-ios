import Foundation

// Finished examples of what each lesson teaches, in versions that share an idea and nothing else.
//
// They are built on the phone from the same shapes, rows and rings a person has, so opening one
// gives art that can be taken apart to see how it was made.

private func flat(_ angle: Float = .pi / 2) -> Quat { Quat(angle: angle, axis: Vec3(1, 0, 0)) }
private func lean(_ angle: Float) -> Quat { Quat(angle: angle, axis: Vec3(0, 0, 1)) }
private func around(_ angle: Float, _ radius: Float, _ y: Float = 0) -> Vec3 { Vec3(cos(angle) * radius, y, sin(angle) * radius) }

extension Bench {
    // MARK: Small things

    /// A candle with its flame, and wax that ran down it.
    func candle(at foot: Vec3, height: Float, width: Float, _ wax: PointColor = Hue.cream, drips: Int = 7, dice: UInt32 = 1) {
        let body = add(.tube, "Candle", Vec3(width, height, width), at: foot, wax, .satin)
        let lip = top(body)
        if drips > 0 {
            let drip = add(
                .egg, "Drip", Vec3(width * 0.3, height * 0.34, width * 0.24),
                at: foot + Vec3(width * 0.46, height * 0.67, 0), wax, .satin, detail: 7)
            ring(drip, drips, around: foot, uneven: true, dice: dice)
        }
        add(.ball, "Wax", Vec3(width * 0.86, width * 0.16, width * 0.86), at: lip - Vec3(0, width * 0.06, 0), wax, .shiny, detail: 8)
        flame(at: lip + Vec3(0, width * 0.06, 0), height: width * 1.5)
    }

    func flame(at foot: Vec3, height: Float) {
        add(.tube, "Wick", Vec3(height * 0.05, height * 0.3, height * 0.05), at: foot, Hue.black, detail: 3)
        add(.egg, "Flame", Vec3(height * 0.42, height, height * 0.42), at: foot + Vec3(0, height * 0.12, 0), Hue.orange, .glow, detail: 9)
    }

    func goblet(at foot: Vec3, height: Float, _ color: PointColor, _ finish: Finish) {
        add(.cone, "Foot", Vec3(height * 0.5, height * 0.14, height * 0.5), at: foot, color, finish, detail: 7)
        add(.tube, "Stem", Vec3(height * 0.1, height * 0.46, height * 0.1), at: foot + Vec3(0, height * 0.08, 0), color, finish, detail: 4)
        add(.ball, "Knot", Vec3(repeating: height * 0.18), at: foot + Vec3(0, height * 0.24, 0), color, finish, detail: 5)
        add(.egg, "Cup", Vec3(height * 0.52, height * 0.6, height * 0.52), at: foot + Vec3(0, height * 0.44, 0), color, finish, detail: 8)
    }

    // MARK: 1. A candle

    static func candle(_ version: Int) -> Bench {
        let b = Bench()
        switch version {
        case 1:
            // Many candles on a stone, which is one candle copied and changed.
            b.add(.ball, "Stone", Vec3(3.1, 0.5, 2.5), at: Vec3(0, -0.16, 0), Hue.gray, detail: 24, of: .stone, grain: 0.5)
            let pebble = b.add(.ball, "Pebble", Vec3(0.34, 0.2, 0.28), at: Vec3(1.62, 0, 0), Hue.gray, detail: 8, of: .stone, grain: 0.25)
            b.ring(pebble, 17, uneven: true, dice: 5)
            let spots: [(x: Float, z: Float, h: Float, w: Float, c: PointColor)] = [
                (-0.05, -0.35, 1.9, 0.46, Hue.cream), (0.62, -0.1, 1.25, 0.5, Hue.white), (-0.72, 0.02, 1.45, 0.42, Hue.white),
                (0.2, 0.5, 0.72, 0.56, Hue.cream), (-0.42, 0.62, 0.42, 0.4, Hue.white), (1.02, 0.42, 0.5, 0.34, Hue.cream),
            ]
            for (i, s) in spots.enumerated() {
                b.candle(at: Vec3(s.x, 0.28, s.z), height: s.h, width: s.w, s.c, drips: 5 + i % 3 * 2, dice: UInt32(i * 7 + 2))
            }
            b.light(.night)
            b.camera = OrbitCamera(target: Vec3(0, 1.02, 0), distance: 7.4, yaw: 0.35, pitch: 0.24)
        case 2:
            // A tall stand: one arm, all the way around.
            let iron = Hue.darkGray
            b.add(.slab, "Foot", Vec3(1.5, 0.16, 1.5), at: .zero, iron, .metal)
            b.add(.cone, "Base", Vec3(1.1, 0.7, 1.1), at: Vec3(0, 0.14, 0), iron, .metal)
            b.add(.tube, "Stem", Vec3(0.2, 3.2, 0.2), at: Vec3(0, 0.5, 0), iron, .metal)
            for (y, r) in [(Float(0.78), Float(0.42)), (1.6, 0.34), (2.3, 0.3), (3.0, 0.44)] {
                b.add(.ball, "Knot", Vec3(r, r * 0.72, r), at: Vec3(0, y, 0), Hue.gold, .metal, detail: 10)
            }
            let arms = 6, far: Float = 1.15
            b.ring(b.add(.tube, "Arm", Vec3(0.1, far, 0.1), at: Vec3(far / 2, 2.98, 0), iron, .metal, turn: lean(1.25), detail: 6), arms)
            b.ring(b.add(.ring, "Curl", Vec3(0.5, 0.5, 0.11), at: Vec3(0.55, 2.66, 0), iron, .metal, detail: 7), arms)
            b.ring(b.add(.ball, "Dish", Vec3(0.5, 0.18, 0.5), at: Vec3(far, 3.3, 0), Hue.gold, .metal, detail: 10), arms)
            b.ring(b.add(.tube, "Candle", Vec3(0.22, 0.72, 0.22), at: Vec3(far, 3.4, 0), Hue.white, .satin, detail: 9), arms)
            b.ring(b.add(.egg, "Flame", Vec3(0.17, 0.4, 0.17), at: Vec3(far, 4.14, 0), Hue.orange, .glow, detail: 8), arms)
            b.add(.ball, "Dish", Vec3(0.6, 0.2, 0.6), at: Vec3(0, 3.62, 0), Hue.gold, .metal, detail: 10)
            b.candle(at: Vec3(0, 3.74, 0), height: 0.95, width: 0.28, Hue.white, drips: 5)
            b.light(.night)
            b.camera = OrbitCamera(target: Vec3(0, 2.75, 0), distance: 11.6, yaw: 0.4, pitch: 0.1)
        default:
            // A bowl, a tube and an egg, and a few rings.
            let brass = Hue.gold
            b.add(.ball, "Dish", Vec3(2.5, 0.5, 2.5), at: .zero, brass, .metal, detail: 22)
            b.add(.ring, "Rim", Vec3(2.5, 2.5, 0.16), at: Vec3(0, 0.22, 0), brass, .metal, turn: flat(), detail: 16)
            b.add(.tube, "Cup", Vec3(0.86, 0.5, 0.86), at: Vec3(0, 0.34, 0), brass, .metal)
            b.add(.ring, "Band", Vec3(0.98, 0.98, 0.14), at: Vec3(0, 0.74, 0), brass, .metal, turn: flat(), detail: 9)
            b.add(.ring, "Handle", Vec3(0.86, 0.86, 0.18), at: Vec3(1.5, 0.06, 0), brass, .metal, detail: 11)
            b.candle(at: Vec3(0, 0.6, 0), height: 1.9, width: 0.62)
            b.light(.night)
            b.camera = OrbitCamera(target: Vec3(0.1, 1.45, 0), distance: 9.2, yaw: 0.3, pitch: 0.3)
        }
        return b
    }

    // MARK: 2. A table

    static func table(_ version: Int) -> Bench {
        let b = Bench()
        switch version {
        case 1:
            // A long one for a feast. Everything on it is a row, and the far side is the near one again.
            let wood = Hue.darkBrown
            let leg = b.add(.block, "Leg", Vec3(0.34, 1.5, 0.34), at: Vec3(0.62, 0, 3.2), wood, .satin, of: .wood, grain: 0.4)
            b.row(b.mirror(leg), 4, step: Vec3(0, 0, -2.13))
            b.row(b.add(.block, "Beam", Vec3(1.5, 0.2, 0.22), at: Vec3(0, 0.45, 3.2), wood, .satin, of: .wood, grain: 0.4), 4, step: Vec3(0, 0, -2.13))
            b.row(b.add(.block, "Plank", Vec3(0.42, 0.16, 7.6), at: Vec3(-0.84, 1.5, 0), Hue.brown, .satin, detail: 16, of: .wood, grain: 0.5), 5, step: Vec3(0.42, 0, 0))
            b.add(.slab, "Cloth", Vec3(0.74, 0.03, 7.7), at: Vec3(0, 1.655, 0), Hue.red, detail: 12, of: .brocade, grain: 0.3)
            b.row(b.mirror(b.add(.tube, "Plate", Vec3(0.56, 0.05, 0.56), at: Vec3(0.68, 1.66, 3.2), Hue.gold, .metal, detail: 10)), 7, step: Vec3(0, 0, -1.06))
            b.row(b.mirror(b.add(.ball, "Bread", Vec3(0.3, 0.2, 0.24), at: Vec3(0.68, 1.69, 3.2), Hue.sand, detail: 8)), 7, step: Vec3(0, 0, -1.06), uneven: true, dice: 3)
            let cup = b.together("Goblet") { b.goblet(at: Vec3(0.44, 1.66, 2.78), height: 0.46, Hue.gold, .metal) }
            b.row(b.mirror(cup), 7, step: Vec3(0, 0, -1.06))
            let light = b.together("Candles") {
                b.add(.ball, "Dish", Vec3(0.6, 0.12, 0.6), at: Vec3(0, 1.67, 2.6), Hue.gold, .metal, detail: 10)
                b.candle(at: Vec3(0, 1.72, 2.6), height: 0.72, width: 0.2, Hue.white, drips: 5)
            }
            b.row(light, 5, step: Vec3(0, 0, -1.3))
            b.mirror(b.add(.block, "Bench", Vec3(0.62, 0.16, 7.2), at: Vec3(1.75, 0.8, 0), Hue.brown, .satin, detail: 14, of: .wood, grain: 0.5))
            b.row(b.mirror(b.add(.block, "Bench leg", Vec3(0.5, 0.8, 0.2), at: Vec3(1.75, 0, 3), wood, detail: 8, of: .wood, grain: 0.4)), 4, step: Vec3(0, 0, -2))
            b.light(.night)
            b.camera = OrbitCamera(target: Vec3(0, 1.2, 0.5), distance: 15, yaw: 0.52, pitch: 0.42)
        case 2:
            // A small one of glass and brass, with tea on it.
            let brass = Hue.gold
            b.ring(b.add(.tube, "Leg", Vec3(0.13, 1.72, 0.13), at: Vec3(0.86, 0, 0), brass, .metal, turn: lean(0.26), detail: 7), 3)
            b.ring(b.add(.ball, "Ball", Vec3(repeating: 0.3), at: Vec3(1.08, 0, 0), brass, .metal, detail: 9), 3)
            b.add(.ring, "Brace", Vec3(1.55, 1.55, 0.1), at: Vec3(0, 0.66, 0), brass, .metal, turn: flat(), detail: 12)
            b.add(.tube, "Top", Vec3(2.9, 0.1, 2.9), at: Vec3(0, 1.66, 0), Hue.teal, .glass, detail: 20)
            b.add(.ring, "Rim", Vec3(3.05, 3.05, 0.17), at: Vec3(0, 1.63, 0), brass, .metal, turn: flat(), detail: 17)
            let y: Float = 1.76, clay = Hue.navy
            b.together("Teapot") {
                let c = Vec3(-0.25, y, -0.2)
                b.add(.ball, "Pot", Vec3(1.0, 0.82, 1.0), at: c, clay, .shiny, detail: 18)
                b.add(.ball, "Lid", Vec3(0.56, 0.2, 0.56), at: c + Vec3(0, 0.72, 0), clay, .shiny, detail: 10)
                b.add(.ball, "Knob", Vec3(repeating: 0.15), at: c + Vec3(0, 0.89, 0), brass, .metal, detail: 7)
                b.add(.cone, "Spout", Vec3(0.26, 0.72, 0.26), at: c + Vec3(-0.58, 0.24, 0), clay, .shiny, turn: lean(0.75), detail: 9)
                b.add(.ring, "Handle", Vec3(0.66, 0.66, 0.13), at: c + Vec3(0.55, 0.12, 0), brass, .metal, detail: 10)
                b.ring(b.add(.ball, "Dot", Vec3(repeating: 0.1), at: c + Vec3(0.47, 0.36, 0), Hue.cream, .shiny, detail: 5), 14, around: c)
            }
            for (i, a) in [Float(0.35), 1.5, 2.65].enumerated() {
                let c = around(a, 1.02, y)
                b.together("Cup") {
                    b.add(.ball, "Saucer", Vec3(0.56, 0.1, 0.56), at: c, Hue.white, .shiny, detail: 10)
                    b.add(.tube, "Cup", Vec3(0.34, 0.26, 0.34), at: c + Vec3(0, 0.07, 0), Hue.white, .shiny, detail: 10)
                    b.add(.tube, "Tea", Vec3(0.27, 0.02, 0.27), at: c + Vec3(0, 0.325, 0), Hue.brown, .shiny, detail: 6)
                    b.add(.ring, "Ear", Vec3(0.19, 0.19, 0.05), at: c + Vec3(0.19, 0.11, 0), Hue.white, .shiny, turn: Quat(angle: Float(i), axis: Vec3(0, 1, 0)), detail: 6)
                }
            }
            b.ring(b.add(.ball, "Cake", Vec3(0.17, 0.13, 0.17), at: Vec3(0.55, y, -0.72), Hue.red, .satin, detail: 7), 5, around: Vec3(0.55, 0, -0.95), uneven: true)
            b.light(.morning, yaw: -0.75, pitch: 0.5)
            b.camera = OrbitCamera(target: Vec3(0, 1.45, 0), distance: 9.5, yaw: 0.3, pitch: 0.4)
        default:
            // Round, with a place for everyone.
            let wood = Hue.brown, dark = Hue.darkBrown, legs = 6, seats = 8
            b.ring(b.add(.tube, "Leg", Vec3(0.24, 1.5, 0.24), at: Vec3(1.15, 0, 0), dark, .satin, detail: 9, of: .wood, grain: 0.3), legs)
            b.ring(b.add(.ball, "Knee", Vec3(0.42, 0.34, 0.42), at: Vec3(1.15, 0.86, 0), dark, detail: 9), legs)
            b.ring(b.add(.ball, "Shoe", Vec3(0.44, 0.24, 0.44), at: Vec3(1.15, 0, 0), dark, detail: 9), legs)
            b.add(.ring, "Brace", Vec3(2.5, 2.5, 0.14), at: Vec3(0, 0.34, 0), dark, turn: flat(), detail: 14)
            b.add(.tube, "Top", Vec3(4.2, 0.2, 4.2), at: Vec3(0, 1.5, 0), wood, .satin, detail: 24, of: .planks, grain: 0.52)
            b.add(.ring, "Edge", Vec3(4.34, 4.34, 0.2), at: Vec3(0, 1.49, 0), dark, .satin, turn: flat(), detail: 20)
            let y: Float = 1.7
            b.ring(b.add(.tube, "Plate", Vec3(0.72, 0.05, 0.72), at: Vec3(1.5, y, 0), Hue.gray, .metal, detail: 12), seats)
            b.ring(b.add(.ball, "Apple", Vec3(0.26, 0.24, 0.26), at: Vec3(1.5, y + 0.04, 0), Hue.red, .shiny, detail: 8), seats, uneven: true, dice: 9)
            let cup = b.together("Goblet") { b.goblet(at: around(0.3, 1.28, y), height: 0.5, Hue.gold, .metal) }
            b.ring(cup, seats)
            b.together("Candles") {
                b.add(.ball, "Dish", Vec3(1.5, 0.22, 1.5), at: Vec3(0, y - 0.03, 0), Hue.gold, .metal, detail: 16)
                b.candle(at: Vec3(0, y + 0.08, 0), height: 1.15, width: 0.3, Hue.cream)
                for (i, a) in [Float(0.5), 2.6, 4.5].enumerated() {
                    b.candle(at: around(a, 0.42, y + 0.06), height: 0.5 + 0.16 * Float(i), width: 0.24, Hue.white, drips: 5, dice: UInt32(i + 3))
                }
            }
            let stool = b.together("Stool") {
                let c = Vec3(3.0, 0, 0)
                b.ring(b.add(.tube, "Leg", Vec3(0.11, 0.84, 0.11), at: c + Vec3(0.24, 0, 0), dark, detail: 5), 4, around: c)
                b.add(.tube, "Seat", Vec3(0.86, 0.14, 0.86), at: c + Vec3(0, 0.82, 0), wood, .satin, detail: 11, of: .wood, grain: 0.35)
                b.add(.ball, "Cushion", Vec3(0.76, 0.2, 0.76), at: c + Vec3(0, 0.9, 0), Hue.darkGreen, detail: 11, of: .brocade, grain: 0.16)
            }
            b.ring(stool, seats)
            b.light(.night)
            b.camera = OrbitCamera(target: Vec3(0, 1.1, 0), distance: 13.4, yaw: 0.25, pitch: 0.46)
        }
        return b
    }

    // MARK: 3. A pillar

    /// One pillar by itself, standing in the middle.
    func pillar(_ version: Int) -> ObjectID {
        together("Pillar") {
            switch version {
            case 1:
                // White stone with grooves, which are sixteen thin tubes.
                let stone = Hue.white
                add(.slab, "Foot", Vec3(1.9, 0.26, 1.9), at: .zero, stone, .satin, of: .marble, grain: 1)
                add(.ring, "Ring", Vec3(1.72, 1.72, 0.34), at: Vec3(0, 0.22, 0), stone, .satin, turn: flat(), detail: 13, of: .marble, grain: 1)
                add(.ring, "Ring", Vec3(1.5, 1.5, 0.24), at: Vec3(0, 0.5, 0), stone, turn: flat(), detail: 12)
                add(.tube, "Body", Vec3(1.1, 5.2, 1.1), at: Vec3(0, 0.3, 0), stone, .satin, of: .marble, grain: 1)
                ring(add(.tube, "Groove", Vec3(0.2, 4.7, 0.2), at: Vec3(0.55, 0.6, 0), stone, .satin, detail: 6, of: .marble, grain: 1), 16)
                add(.ring, "Ring", Vec3(1.5, 1.5, 0.22), at: Vec3(0, 5.28, 0), stone, turn: flat(), detail: 12)
                ring(add(.egg, "Leaf", Vec3(0.34, 0.8, 0.22), at: Vec3(0.66, 5.44, 0), Hue.gold, .metal, turn: lean(-0.45), detail: 8), 12)
                add(.cone, "Head", Vec3(1.9, 0.9, 1.9), at: Vec3(0, 5.4, 0), stone, turn: Quat(angle: .pi, axis: Vec3(1, 0, 0)), detail: 12)
                add(.slab, "Cap", Vec3(2.1, 0.26, 2.1), at: Vec3(0, 6.26, 0), stone, .satin, of: .marble, grain: 1)
            case 2:
                // Glass and light, from a place nobody has been.
                let dark = Hue.navy
                add(.tube, "Foot", Vec3(1.9, 0.3, 1.9), at: .zero, dark, .shiny)
                add(.ball, "Root", Vec3(1.5, 1.2, 1.5), at: Vec3(0, 0.1, 0), dark, .shiny)
                add(.tube, "Heart", Vec3(0.34, 4.4, 0.34), at: Vec3(0, 1.1, 0), Hue.teal, .glow, detail: 9)
                ring(add(.egg, "Shell", Vec3(0.3, 2.5, 0.36), at: Vec3(0.5, 1.0, 0), dark, .shiny, detail: 11), 5)
                ring(add(.egg, "Shell", Vec3(0.26, 2.3, 0.32), at: around(.pi / 5, 0.48, 3.05), Hue.purple, .shiny, detail: 11), 5)
                add(.ring, "Ring", Vec3(1.5, 1.5, 0.2), at: Vec3(0, 3.1, 0), Hue.gold, .metal, turn: flat(), detail: 12)
                ring(add(.ball, "Bead", Vec3(repeating: 0.2), at: Vec3(0.74, 3.1, 0), Hue.sky, .glow, detail: 6), 10)
                add(.ball, "Crown", Vec3(1.5, 1.1, 1.5), at: Vec3(0, 5.0, 0), dark, .shiny)
                ring(add(.cone, "Thorn", Vec3(0.24, 1.1, 0.24), at: Vec3(0.72, 5.5, 0), Hue.purple, .shiny, turn: lean(-0.5), detail: 8), 9)
                add(.tube, "Cap", Vec3(1.9, 0.24, 1.9), at: Vec3(0, 6.26, 0), dark, .shiny)
            default:
                // Eight thin ones around a thick one, tied with gold.
                let stone = Hue.sand, pale = Hue.clay
                add(.tube, "Foot", Vec3(2.2, 0.34, 2.2), at: .zero, stone, of: .blocks, grain: 0.34)
                add(.tube, "Step", Vec3(1.9, 0.3, 1.9), at: Vec3(0, 0.32, 0), pale, of: .stone, grain: 0.6)
                add(.tube, "Body", Vec3(1.0, 5.2, 1.0), at: Vec3(0, 0.5, 0), stone, of: .blocks, grain: 0.5)
                ring(add(.tube, "Shaft", Vec3(0.3, 4.9, 0.3), at: Vec3(0.62, 0.6, 0), pale, detail: 9, of: .stone, grain: 0.7), 8)
                ring(add(.ball, "Shoe", Vec3(0.48, 0.34, 0.48), at: Vec3(0.66, 0.6, 0), stone, detail: 9), 8)
                for y in [Float(2.1), 3.9] { add(.ring, "Band", Vec3(1.78, 1.78, 0.2), at: Vec3(0, y, 0), Hue.gold, .metal, turn: flat(), detail: 13) }
                ring(add(.ball, "Bud", Vec3(0.44, 0.52, 0.44), at: Vec3(0.68, 5.3, 0), Hue.gold, .metal, detail: 9), 8)
                add(.cone, "Head", Vec3(2.2, 0.85, 2.2), at: Vec3(0, 5.42, 0), pale, turn: Quat(angle: .pi, axis: Vec3(1, 0, 0)), of: .stone, grain: 0.7)
                add(.tube, "Cap", Vec3(2.3, 0.3, 2.3), at: Vec3(0, 6.22, 0), stone, of: .blocks, grain: 0.32)
            }
        }
    }

    static func pillar(_ version: Int) -> Bench {
        let b = Bench(), one = b.pillar(version)
        // From one to a hall full.
        b.move(one, by: Vec3(2.6, 0, 1.5))
        b.row(b.mirror(one), version == 2 ? 6 : 7, step: Vec3(0, 0, -3.4))
        switch version {
        case 1:
            b.row(b.mirror(b.add(.block, "Beam", Vec3(1.6, 0.9, 3.4), at: Vec3(2.6, 6.52, 1.5), Hue.white, .satin, detail: 10, of: .marble, grain: 1.2)), 7, step: Vec3(0, 0, -3.4))
            b.add(.slab, "Floor", Vec3(11, 0.1, 27), at: Vec3(0, -0.06, -8.7), Hue.white, .shiny, detail: 24, of: .checks, grain: 1.35)
            b.light(.midday, yaw: 1.15, pitch: 0.62)
            b.camera = OrbitCamera(target: Vec3(0, 3.0, -4), distance: 17, yaw: 0.24, pitch: 0.06)
        case 2:
            b.add(.slab, "Path", Vec3(3, 0.06, 26), at: Vec3(0, -0.03, -8), Hue.navy, .shiny, detail: 20)
            b.light(.night)
            b.camera = OrbitCamera(target: Vec3(0, 3.1, -4), distance: 16, yaw: 0.1, pitch: 0.05)
        default:
            b.add(.slab, "Carpet", Vec3(2, 0.06, 26), at: Vec3(0, -0.02, -8), Hue.red, detail: 20, of: .brocade, grain: 0.55)
            b.add(.slab, "Floor", Vec3(11, 0.06, 27), at: Vec3(0, -0.055, -8.7), Hue.sand, detail: 24, of: .blocks, grain: 0.7)
            b.light(.sunset, yaw: 1.25, pitch: 0.3)
            b.camera = OrbitCamera(target: Vec3(0.2, 2.9, -3), distance: 16.5, yaw: 0.32, pitch: 0.08)
        }
        return b
    }

    // MARK: 4. A seat for a king

    static func seat(_ version: Int) -> Bench {
        let b = Bench()
        switch version {
        case 1:
            // Ice: a row of cones, no two alike.
            let ice = Hue.sky
            for (i, w) in [Float(6), 4.9, 3.8].enumerated() {
                b.add(.tube, "Step", Vec3(w, 0.34, w), at: Vec3(0, Float(i) * 0.32, 0), i == 1 ? Hue.white : ice, .shiny, detail: 18, of: .cracked, grain: 0.7)
            }
            let y: Float = 0.98
            b.add(.block, "Seat", Vec3(1.7, 1.0, 1.5), at: Vec3(0, y, 0.1), Hue.blue, .shiny, of: .cracked, grain: 0.5)
            b.add(.ball, "Cushion", Vec3(1.5, 0.34, 1.3), at: Vec3(0, y + 0.86, 0.15), Hue.white)
            b.add(.block, "Back", Vec3(1.7, 3.0, 0.4), at: Vec3(0, y, -0.72), Hue.blue, .shiny, of: .cracked, grain: 0.5)
            b.add(.cone, "Spike", Vec3(0.62, 4.4, 0.5), at: Vec3(0, y + 0.6, -0.85), ice, .glass, detail: 12)
            for (x, h, t) in [(Float(0.45), Float(3.7), Float(-0.09)), (0.85, 2.9, -0.2), (1.2, 2.1, -0.34), (1.5, 1.35, -0.5)] {
                b.mirror(b.add(.cone, "Spike", Vec3(0.5, h, 0.42), at: Vec3(x, y + 0.4, -0.85), ice, .glass, turn: lean(t), detail: 11))
            }
            b.mirror(b.add(.block, "Arm", Vec3(0.34, 0.62, 1.5), at: Vec3(0.98, y + 0.8, 0.1), Hue.blue, .shiny, detail: 10))
            b.mirror(b.add(.ball, "Orb", Vec3(repeating: 0.46), at: Vec3(0.98, y + 1.38, 0.72), Hue.sky, .glow, detail: 10))
            b.ring(b.add(.cone, "Shard", Vec3(0.5, 1.5, 0.5), at: Vec3(0, 0, -3.3), ice, .glass, detail: 9), 15, uneven: true, dice: 12)
            b.light(.night, brightness: 1.5)
            b.camera = OrbitCamera(target: Vec3(0, 2.2, 0), distance: 14, yaw: 0.28, pitch: 0.12)
        case 2:
            // What is left of one, a thousand years later.
            let stone = Hue.clay
            b.add(.ball, "Hill", Vec3(13, 1.6, 11), at: Vec3(0, -1.2, -0.6), Pattern.ground.usualColor!, detail: 26, of: .ground, grain: 0.5)
            for (i, w) in [Float(6.0), 4.8, 3.7].enumerated() {
                b.add(.block, "Step", Vec3(w, 0.42, w * 0.84), at: Vec3(0, 0.1 + Float(i) * 0.4, 0.1), stone, detail: 16, of: .mossy, grain: 0.42)
            }
            let y: Float = 1.3
            b.add(.block, "Seat", Vec3(1.9, 1.0, 1.6), at: Vec3(0, y, 0), stone, detail: 16, of: .mossy, grain: 0.5)
            b.add(.block, "Back", Vec3(1.9, 3.9, 0.5), at: Vec3(0, y, -0.8), stone, detail: 18, of: .mossy, grain: 0.5)
            b.mirror(b.add(.block, "Shoulder", Vec3(0.62, 3.0, 0.66), at: Vec3(1.1, y, -0.8), stone, turn: lean(-0.04), detail: 14, of: .mossy, grain: 0.44))
            b.mirror(b.add(.ball, "Knob", Vec3(0.66, 0.6, 0.66), at: Vec3(1.17, y + 2.9, -0.8), stone, detail: 11, of: .stone, grain: 0.4))
            b.mirror(b.add(.block, "Arm", Vec3(0.44, 1.5, 1.7), at: Vec3(1.1, y, 0.05), stone, detail: 13, of: .mossy, grain: 0.44))
            b.add(.ring, "Sun", Vec3(1.1, 1.1, 0.4), at: Vec3(0, y + 2.4, -0.58), stone, detail: 12, of: .stone, grain: 0.4)
            b.mirror(b.add(.tube, "Broken pillar", Vec3(1.1, 4.6, 1.1), at: Vec3(3.5, -0.3, -1.6), stone, detail: 16, of: .mossy, grain: 0.5))
            b.add(.tube, "Fallen pillar", Vec3(1.05, 3.8, 1.05), at: Vec3(-3.3, -0.3, 2.3), stone, turn: Quat(angle: 0.5, axis: Vec3(0, 1, 0)) * lean(1.52), detail: 16, of: .mossy, grain: 0.5)
            b.ring(b.add(.block, "Rubble", Vec3(0.6, 0.44, 0.5), at: Vec3(3.7, -0.32, 1.4), stone, detail: 8, of: .stone, grain: 0.4), 19, uneven: true, dice: 44)
            b.ring(b.add(.cone, "Grass", Vec3(0.09, 0.62, 0.09), at: Vec3(3.1, -0.16, 1), Hue.green, detail: 4), 46, uneven: true, dice: 7)
            b.ring(b.add(.cone, "Grass", Vec3(0.08, 0.5, 0.08), at: Vec3(4.1, -0.24, 0.6), Hue.lime, detail: 4), 52, uneven: true, dice: 3)
            b.light(.morning, yaw: -2.2, pitch: 0.5, brightness: 1.15)
            b.camera = OrbitCamera(target: Vec3(0, 2.0, 0), distance: 15, yaw: 0.34, pitch: 0.08)
        default:
            // Gold and red, on steps.
            let gold = Hue.gold, red = Hue.red, dark = Hue.darkBrown
            for (i, w) in [Float(6.2), 5.1, 4.0].enumerated() {
                b.add(.block, "Step", Vec3(w, 0.34, w * 0.84), at: Vec3(0, Float(i) * 0.33, 0.1), i == 1 ? Hue.sand : Hue.white, .satin, detail: 16, of: .marble, grain: 0.9)
            }
            let y: Float = 1.0
            b.add(.slab, "Carpet", Vec3(1.5, 0.04, 2.2), at: Vec3(0, y - 0.01, 0.9), red, detail: 10, of: .brocade, grain: 0.3)
            b.add(.block, "Seat", Vec3(1.8, 0.8, 1.6), at: Vec3(0, y + 0.2, 0), dark, .satin, of: .wood, grain: 0.4)
            b.mirror(b.add(.ball, "Paw", Vec3(0.44, 0.34, 0.5), at: Vec3(0.78, y, 0.68), gold, .metal, detail: 10))
            b.mirror(b.add(.ball, "Paw", Vec3(0.44, 0.34, 0.5), at: Vec3(0.78, y, -0.66), gold, .metal, detail: 10))
            b.row(b.add(.ball, "Stud", Vec3(repeating: 0.14), at: Vec3(-0.72, y + 0.52, 0.8), gold, .metal, detail: 6), 9, step: Vec3(0.18, 0, 0))
            b.add(.block, "Cushion", Vec3(1.56, 0.36, 1.4), at: Vec3(0, y + 0.96, 0.06), red, detail: 16, of: .brocade, grain: 0.26)
            b.add(.block, "Back", Vec3(1.8, 3.4, 0.34), at: Vec3(0, y + 0.3, -0.72), dark, .satin, detail: 16, of: .wood, grain: 0.5)
            b.add(.block, "Velvet", Vec3(1.34, 2.1, 0.2), at: Vec3(0, y + 1.3, -0.58), red, detail: 16, of: .brocade, grain: 0.3)
            for i in 0..<3 {
                b.row(b.add(.ball, "Button", Vec3(0.12, 0.12, 0.1), at: Vec3(-0.45, y + 1.7 + Float(i) * 0.5, -0.47), gold, .metal, detail: 5), 4, step: Vec3(0.3, 0, 0))
            }
            b.mirror(b.add(.tube, "Post", Vec3(0.3, 4.0, 0.3), at: Vec3(1.0, y, -0.72), gold, .metal, detail: 11))
            b.mirror(b.add(.ball, "Knob", Vec3(repeating: 0.5), at: Vec3(1.0, y + 3.95, -0.72), gold, .metal, detail: 12))
            b.mirror(b.add(.cone, "Tip", Vec3(0.22, 0.5, 0.22), at: Vec3(1.0, y + 4.38, -0.72), gold, .metal, detail: 8))
            b.add(.slab, "Shelf", Vec3(1.9, 0.14, 0.44), at: Vec3(0, y + 3.66, -0.72), gold, .metal, detail: 10)
            b.row(b.add(.cone, "Crown", Vec3(0.2, 0.62, 0.2), at: Vec3(-0.66, y + 3.78, -0.72), gold, .metal, detail: 7), 7, step: Vec3(0.22, 0, 0))
            b.add(.ring, "Sun", Vec3(0.86, 0.86, 0.16), at: Vec3(0, y + 4.1, -0.66), gold, .metal, detail: 11)
            b.add(.ball, "Jewel", Vec3(0.5, 0.5, 0.3), at: Vec3(0, y + 4.28, -0.66), red, .shiny, detail: 10)
            b.mirror(b.add(.block, "Arm", Vec3(0.34, 0.22, 1.5), at: Vec3(1.0, y + 1.72, 0), gold, .metal, detail: 11))
            b.mirror(b.add(.tube, "Rest", Vec3(0.24, 1.72, 0.24), at: Vec3(1.0, y, 0.62), gold, .metal, detail: 9))
            b.mirror(b.add(.ball, "Hand", Vec3(0.42, 0.38, 0.42), at: Vec3(1.0, y + 1.76, 0.66), gold, .metal, detail: 10))
            let stand = Bench.candle(2)
            b.mirror(b.bring(stand, "Candle stand", height: 4.1, at: Vec3(2.55, 0.33, 0.9)))
            b.light(.night, brightness: 1.3)
            b.camera = OrbitCamera(target: Vec3(0, 2.6, 0), distance: 14.6, yaw: 0.26, pitch: 0.1)
        }
        return b
    }
}
