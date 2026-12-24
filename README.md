# Pulso

La HUAWEI Band 10 en el iPhone, sin nube ni anuncios. Sustituye a Huawei Health para lo diario: pasos, pulso, sueño, oxígeno, HRV y estrés, leídos por Bluetooth y guardados solo en el teléfono. También sus alarmas, sus ajustes, el clima y hacerla sonar cuando se pierde.

- iOS 26. Hecha para la Band 10 (NOR-B29).
- Se instala con SideStore, con esta fuente: `https://github.com/guapo3266/pulso/releases/latest/download/apps.json`
- No hace falta restablecer la pulsera, pero sí el ID de la cuenta Huawei con la que se configuró.
- **Liberar** deja la pulsera a Huawei Health hasta que la vuelvas a tomar.

El clima es de [Open-Meteo](https://open-meteo.com) (CC BY 4.0). Al activarlo, ese servicio recibe tu ubicación aproximada; nada más sale del teléfono.

No está hecha ni respaldada por Huawei. No es un producto sanitario.

## Compilar

El proyecto se genera con [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`xcodegen generate`) y necesita Xcode 26. El núcleo se prueba sin simulador: `swift test --package-path Packages/BandKit`.

## Licencia

AGPL-3.0. El protocolo y la conexión vienen de [HuaSideload](https://github.com/burak4arslan/huawei-watch-sideload-ios) y [Gadgetbridge](https://codeberg.org/Freeyourgadget/Gadgetbridge), ambos AGPL-3.0. Lo que una Band 10 hace distinto se aprendió de [Huawhoop](https://github.com/Kuberwastaken/Huawhoop) y de pruebas en una pulsera real.
