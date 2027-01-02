# Pulso

**[pulso.calaco.dev](https://pulso.calaco.dev/)**: cómo se ve y [cómo se instala](https://pulso.calaco.dev/#instalar), paso a paso.

La HUAWEI Band 10 en el iPhone, sin nube ni anuncios. Sustituye a Huawei Health para lo diario: pasos, pulso, sueño, oxígeno, HRV, estrés y entrenamientos, leídos por Bluetooth y guardados solo en el teléfono. También sus alarmas, sus ajustes, el clima, hacerla sonar cuando se pierde y carátulas nuevas: archivos `.hwt` o una foto tuya.

- iOS 26. Hecha para la Band 10 (NOR-B29), la única con la que está probada.
- Con otros relojes de Huawei y algunos de Honor puede emparejar y poner carátulas, en teoría: nadie lo ha probado todavía. El sueño, el estrés y los entrenamientos se leen como los da una Band 10. En los WATCH GT y FIT con firmware 6.0.0.32 o posterior, una carátula nueva ocupa el lugar de otra descargada de la tienda de Huawei.
- En español, inglés, portugués, francés, alemán, italiano, ruso, chino, japonés y coreano: el idioma del iPhone.
- Se instala con SideStore, con esta fuente: `https://github.com/guapo3266/pulso/releases/latest/download/apps.json`
- No hace falta restablecer la pulsera, pero sí el ID de la cuenta Huawei con la que se configuró. Los relojes más antiguos piden además su dirección MAC.
- **Liberar** deja la pulsera a Huawei Health hasta que la vuelvas a tomar.

**Respaldo** guarda todo el historial en un archivo (JSON, o tablas CSV en un ZIP) y lo vuelve a leer sin duplicar nada. No lleva claves, el ID de cuenta ni ubicaciones, pero sí tus datos de salud, sin cifrar.

El clima es de [Open-Meteo](https://open-meteo.com) (CC BY 4.0). Al activarlo, ese servicio recibe tu ubicación aproximada; nada más sale del teléfono.

No está hecha ni respaldada por Huawei. No es un producto sanitario.

## Compilar

El proyecto se genera con [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`xcodegen generate`) y necesita Xcode 26. El núcleo se prueba sin simulador: `swift test --package-path Packages/BandKit`.

## Licencia

AGPL-3.0. El protocolo y la conexión vienen de [HuaSideload](https://github.com/burak4arslan/huawei-watch-sideload-ios) y [Gadgetbridge](https://codeberg.org/Freeyourgadget/Gadgetbridge), ambos AGPL-3.0. Lo que una Band 10 hace distinto se aprendió de [Huawhoop](https://github.com/Kuberwastaken/Huawhoop) y de pruebas en una pulsera real. El formato de las carátulas es el que describe [band9-watchface-generator](https://github.com/daiyuxiang520/band9-watchface-generator) (MIT); su aviso está en [Avisos.md](Avisos.md).
