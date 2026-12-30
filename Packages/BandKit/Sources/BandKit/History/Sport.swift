import Foundation

// What Huawei's numbers for workouts stand for (Gadgetbridge, HuaweiWorkoutGbParser.HuaweiActivityType), with a symbol for each
struct Sport: Equatable {
    // In Spanish always: it goes to the tables of the backup, and is the key of its translations
    var name: String
    var symbol: String

    init(_ name: String, _ symbol: String) {
        self.name = name
        self.symbol = "figure." + symbol
    }

    var title: String { Bundle.main.localizedString(forKey: name, value: nil, table: nil) }

    static let other = Sport("Entrenamiento", "mixed.cardio")

    static let all: [Int: Sport] = [
        1: Sport("Correr", "run"), 2: Sport("Caminar", "walk"), 3: Sport("Ciclismo", "outdoor.cycle"), 4: Sport("Montaña", "hiking"),
        5: Sport("Cinta de correr", "run.treadmill"), 6: Sport("Natación", "pool.swim"), 7: Sport("Bicicleta estática", "indoor.cycle"),
        8: Sport("Aguas abiertas", "open.water.swim"), 11: Sport("Trail", "run"), 13: Sport("Caminar en interior", "walk.treadmill"),
        14: Sport("Senderismo", "hiking"), 21: Sport("Saltar la cuerda", "jumprope"), 22: Sport("Buceo libre", "open.water.swim"),
        23: Sport("Apnea", "open.water.swim"), 24: Sport("Prueba de apnea", "open.water.swim"), 25: Sport("Buceo", "open.water.swim"),

        128: Sport("Ping-pong", "table.tennis"), 129: Sport("Bádminton", "badminton"), 130: Sport("Tenis", "tennis"), 131: Sport("Fútbol", "outdoor.soccer"),
        132: Sport("Baloncesto", "basketball"), 133: Sport("Voleibol", "volleyball"), 134: Sport("Elíptica", "elliptical"), 135: Sport("Máquina de remo", "indoor.rowing"),
        136: Sport("Escaladora", "stair.stepper"), 137: Sport("Yoga", "yoga"), 138: Sport("Pilates", "pilates"), 139: Sport("Aeróbic", "step.training"),
        140: Sport("Fuerza", "strengthtraining.traditional"), 141: Sport("Spinning", "indoor.cycle"), 142: Sport("Caminadora de aire", "elliptical"),
        143: Sport("HIIT", "highintensity.intervaltraining"), 145: Sport("CrossFit", "cross.training"), 146: Sport("Funcional", "strengthtraining.functional"),
        147: Sport("Acondicionamiento", "mixed.cardio"), 148: Sport("Taekwondo", "martial.arts"), 149: Sport("Boxeo", "boxing"), 150: Sport("Combate", "kickboxing"),
        151: Sport("Kárate", "martial.arts"), 152: Sport("Esgrima", "fencing"), 153: Sport("Danza del vientre", "dance"), 154: Sport("Jazz", "dance"),
        155: Sport("Baile latino", "socialdance"), 156: Sport("Ballet", "barre"), 157: Sport("Core", "core.training"), 158: Sport("Body Combat", "kickboxing"),
        159: Sport("Kendo", "fencing"), 160: Sport("Barra fija", "gymnastics"), 161: Sport("Barras paralelas", "gymnastics"), 162: Sport("Baile urbano", "dance"),
        163: Sport("Patinaje", "ice.skating"), 164: Sport("Artes marciales", "martial.arts"), 165: Sport("Baile en grupo", "socialdance"),
        166: Sport("Taichí", "taichi"), 167: Sport("Baile", "dance"), 168: Sport("Hula-hula", "play"), 169: Sport("Frisbee", "disc.sports"),
        170: Sport("Dardos", "play"), 171: Sport("Tiro con arco", "archery"), 172: Sport("Equitación", "equestrian.sports"), 173: Sport("Láser", "play"),
        174: Sport("Cometa", "play"), 175: Sport("Tira y afloja", "play"), 176: Sport("Columpio", "play"), 177: Sport("Escaleras", "stairs"),
        178: Sport("Obstáculos", "track.and.field"), 179: Sport("Billar", "play"), 180: Sport("Bolos", "bowling"), 181: Sport("Jianzi", "play"),
        182: Sport("Balonmano", "handball"), 183: Sport("Béisbol", "baseball"), 184: Sport("Sóftbol", "softball"), 185: Sport("Críquet", "cricket"),
        186: Sport("Rugby", "rugby"), 187: Sport("Fútbol playa", "outdoor.soccer"), 188: Sport("Vóley playa", "volleyball"), 189: Sport("Gateball", "hockey"),
        190: Sport("Hockey", "hockey"), 191: Sport("Squash", "squash"), 192: Sport("Sepak takraw", "volleyball"), 193: Sport("Balón prisionero", "handball"),
        194: Sport("Vela", "sailing"), 195: Sport("Surf", "surfing"), 196: Sport("Pesca", "fishing"), 197: Sport("Rafting", "outdoor.rowing"),
        198: Sport("Bote dragón", "outdoor.rowing"), 199: Sport("Canoa", "outdoor.rowing"), 200: Sport("Remo", "outdoor.rowing"), 201: Sport("Moto acuática", "surfing"),
        202: Sport("Paddle surf", "surfing"), 203: Sport("Patinaje sobre hielo", "ice.skating"), 204: Sport("Hockey sobre hielo", "ice.hockey"),
        205: Sport("Curling", "curling"), 206: Sport("Bobsleigh", "snowboarding"), 207: Sport("Trineo", "snowboarding"), 208: Sport("Biatlón", "skiing.crosscountry"),
        209: Sport("Monopatín", "skateboarding"), 210: Sport("Escalada", "climbing"), 211: Sport("Puenting", "climbing"), 212: Sport("Parkour", "track.and.field"),
        213: Sport("BMX", "outdoor.cycle"), 214: Sport("Orientación", "hiking"), 215: Sport("Paracaidismo", "play"), 216: Sport("Automovilismo", "play"),
        223: Sport("Videojuegos", "play"), 224: Sport("Pádel", "racquetball"),
    ]
}

extension Workout {
    var sport: Sport { Sport.all[kind] ?? .other }
}
