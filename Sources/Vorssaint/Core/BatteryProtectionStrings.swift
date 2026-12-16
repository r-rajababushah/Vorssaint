// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

struct BatteryProtectionFeatureStrings {
    let title: String
    let hubDescription: String
    let description: String
    let enableLabel: String
    let balancedTitle: String
    let balancedCaption: String
    let maximumTitle: String
    let maximumCaption: String
    let customTitle: String
    let customCaption: String
    let offTitle: String
    let offCaption: String
    let limitFormat: String
    let hardwareLimitFormat: String
    let pausedStatusFormat: String
    let chargingTowardFormat: String
    let onBatteryStatusFormat: String
    let fullChargeStatus: String
    let topUpOnceButton: String
    let topUpActiveBadge: String
    let resumeLimitButton: String
    let helperRequired: String
    let authorizeButton: String
    let openLoginItemsButton: String
    let repairButton: String
    let unsupportedText: String
    let hardwareUnsupportedHint: String
}

extension FeatureStrings {
    static func batteryProtection(_ language: AppLanguage) -> BatteryProtectionFeatureStrings {
        switch language {
        case .enUS: return .enUS
        case .ptBR: return .ptBR
        case .tr: return .tr
        case .ru: return .ru
        case .es: return .es
        case .sk: return .sk
        case .de: return .de
        case .fr: return .fr
        case .it: return .it
        case .ja: return .ja
        case .ko: return .ko
        case .uk: return .uk
        case .zhHans: return .zhHans
        case .zhTW: return .zhTW
        case .zhHK: return .zhHK
        }
    }
}

extension BatteryProtectionFeatureStrings {
    static let enUS = BatteryProtectionFeatureStrings(
        title: "Battery protection",
        hubDescription: "Stop charging at your chosen percentage limit (default 90%) to reduce battery wear on plugged-in MacBooks",
        description: "Keeping your battery at full (100%) charge for a long time can reduce its lifespan. Choose an option below to protect your battery and make it last longer.",
        enableLabel: "Battery protection",
        balancedTitle: "Balanced (Stop at 90%)",
        balancedCaption: "My battery will stop charging when it reaches 90%.",
        maximumTitle: "Maximum (Stop at 80%)",
        maximumCaption: "Stops charging at 80% (maximum battery lifespan).",
        customTitle: "Custom",
        customCaption: "Set a custom charging limit (60–95%).",
        offTitle: "Off (100%)",
        offCaption: "Charge normally to 100%.",
        limitFormat: "Stop at %d%%",
        hardwareLimitFormat: "SMC limit: %d%%",
        pausedStatusFormat: "Protected at %d%% · Charging paused at %d%%",
        chargingTowardFormat: "Charging toward %d%% limit (currently %d%%)",
        onBatteryStatusFormat: "On battery (%d%%) · Will stop charging at %d%%",
        fullChargeStatus: "Charging normally to 100%",
        topUpOnceButton: "Charge to 100% (once)",
        topUpActiveBadge: "100% (once)",
        resumeLimitButton: "Resume limit",
        helperRequired: "Allow the Vorssaint Helper in Login Items so Vorssaint can enforce the hardware charging limit.",
        authorizeButton: "Allow",
        openLoginItemsButton: "Open Login Items",
        repairButton: "Repair",
        unsupportedText: "Your Mac does not expose a controllable battery charging limit.",
        hardwareUnsupportedHint: "Requires a MacBook internal battery and supported SMC"
    )

    static let ptBR = BatteryProtectionFeatureStrings(
        title: "Proteção da bateria",
        hubDescription: "Interrompa a carga no limite escolhido (padrão 90%) para reduzir o desgaste da bateria no MacBook ligado na tomada",
        description: "Manter a bateria carregada a 100% por muito tempo pode reduzir sua vida útil. Escolha uma opção abaixo para proteger a bateria.",
        enableLabel: "Proteção da bateria",
        balancedTitle: "Equilibrado (parar em 90%)",
        balancedCaption: "Minha bateria vai parar de carregar ao atingir 90%.",
        maximumTitle: "Máximo (parar em 80%)",
        maximumCaption: "Para de carregar ao atingir 80% para maior vida útil.",
        customTitle: "Personalizado",
        customCaption: "Defina um limite de carga entre 60% e 95%.",
        offTitle: "Desativado (100%)",
        offCaption: "Carregar normalmente até 100%.",
        limitFormat: "Parar em %d%%",
        hardwareLimitFormat: "Limite SMC: %d%%",
        pausedStatusFormat: "Protegida em %d%% · Carga pausada em %d%%",
        chargingTowardFormat: "Carregando até %d%% (atual %d%%)",
        onBatteryStatusFormat: "Na bateria (%d%%) · Vai parar em %d%%",
        fullChargeStatus: "Carregando normalmente até 100%",
        topUpOnceButton: "Carregar até 100% uma vez",
        topUpActiveBadge: "100% uma vez",
        resumeLimitButton: "Retomar limite",
        helperRequired: "Permita o Vorssaint Helper em Itens de Início para controlar o limite de carga.",
        authorizeButton: "Permitir",
        openLoginItemsButton: "Abrir Itens de Início",
        repairButton: "Reparar",
        unsupportedText: "Este Mac não expõe controle de limite de carga.",
        hardwareUnsupportedHint: "Requer bateria interna de MacBook e SMC compatível"
    )

    static let tr = BatteryProtectionFeatureStrings(
        title: "Pil koruması",
        hubDescription: "Fişe takılı MacBook’ta pil aşınmasını azaltmak için şarjı seçilen yüzde sınırında (varsayılan %90) durdurun",
        description: "Pilinizi uzun süre %100 tam şarjda tutmak ömrünü azaltabilir. Pilinizi korumak ve ömrünü uzatmak için bir seçenek seçin.",
        enableLabel: "Pil koruması",
        balancedTitle: "Dengeli (%90’da durdur)",
        balancedCaption: "Pilim %90 seviyesine ulaştığında şarj olmayı durduracak.",
        maximumTitle: "Maksimum (%80’de durdur)",
        maximumCaption: "Maksimum pil ömrü için %80’de şarjı durdurur.",
        customTitle: "Özel",
        customCaption: "%60 ile %95 arasında özel bir şarj sınırı ayarlayın.",
        offTitle: "Kapalı (%100)",
        offCaption: "Normal şekilde %100’e kadar şarj et.",
        limitFormat: "%%%d’de durdur",
        hardwareLimitFormat: "SMC sınırı: %%%d",
        pausedStatusFormat: "%%%d’de korundu · %%%d seviyesinde duraklatıldı",
        chargingTowardFormat: "%%%d sınırına şarj oluyor (şu an %%%d)",
        onBatteryStatusFormat: "Pilde (%%%d) · %%%d’de duracak",
        fullChargeStatus: "Normal şekilde %100’e kadar şarj ediliyor",
        topUpOnceButton: "Bir kez %100 şarj et",
        topUpActiveBadge: "Bir kez %100",
        resumeLimitButton: "Sınırı sürdür",
        helperRequired: "Donanım şarj sınırını uygulamak için Oturum Açma Öğeleri’nden Vorssaint Helper’a izin verin.",
        authorizeButton: "İzin ver",
        openLoginItemsButton: "Oturum Açma Öğelerini Aç",
        repairButton: "Onar",
        unsupportedText: "Mac’iniz kontrol edilebilir bir pil şarj sınırı sunmuyor.",
        hardwareUnsupportedHint: "MacBook dahili pili ve uyumlu SMC gerektirir"
    )

    static let ru = BatteryProtectionFeatureStrings(
        title: "Защита аккумулятора",
        hubDescription: "Останавливайте зарядку на выбранном уровне (по умолчанию 90%) для продления срока службы аккумулятора MacBook",
        description: "Постоянное поддержание заряда аккумулятора на 100% может сократить срок его службы. Выберите вариант ниже для защиты батареи.",
        enableLabel: "Защита аккумулятора",
        balancedTitle: "Сбалансированная (стоп на 90%)",
        balancedCaption: "Зарядка аккумулятора остановится при достижении 90%.",
        maximumTitle: "Максимальная (стоп на 80%)",
        maximumCaption: "Останавливает зарядку на 80% для максимального ресурса.",
        customTitle: "Свой предел",
        customCaption: "Задайте ограничение зарядки от 60% до 95%.",
        offTitle: "Выкл. (100%)",
        offCaption: "Заряжать как обычно до 100%.",
        limitFormat: "Стоп на %d%%",
        hardwareLimitFormat: "Предел SMC: %d%%",
        pausedStatusFormat: "Лимит %d%% · Зарядка на паузе (%d%%)",
        chargingTowardFormat: "Зарядка до %d%% (сейчас %d%%)",
        onBatteryStatusFormat: "От батареи (%d%%) · Лимит %d%%",
        fullChargeStatus: "Обычная зарядка до 100%",
        topUpOnceButton: "Зарядить до 100% один раз",
        topUpActiveBadge: "До 100% 1 раз",
        resumeLimitButton: "Вернуть лимит",
        helperRequired: "Разрешите Vorssaint Helper в объектах входа для управления порогом зарядки.",
        authorizeButton: "Разрешить",
        openLoginItemsButton: "Открыть объекты входа",
        repairButton: "Исправить",
        unsupportedText: "Этот Mac не поддерживает аппаратное ограничение зарядки.",
        hardwareUnsupportedHint: "Требуется встроенный аккумулятор MacBook и совместимый SMC"
    )

    static let es = BatteryProtectionFeatureStrings(
        title: "Protección de la batería",
        hubDescription: "Detén la carga en el porcentaje elegido (90% por defecto) para reducir el desgaste de la batería del MacBook",
        description: "Mantener la batería al 100% durante mucho tiempo puede reducir su vida útil. Elige una opción para proteger la batería y alargar su duración.",
        enableLabel: "Protección de la batería",
        balancedTitle: "Equilibrada (parar al 90%)",
        balancedCaption: "La batería dejará de cargarse al alcanzar el 90%.",
        maximumTitle: "Máxima (parar al 80%)",
        maximumCaption: "Detiene la carga al 80% para prolongar su vida útil.",
        customTitle: "Personalizada",
        customCaption: "Define un límite de carga entre 60% y 95%.",
        offTitle: "Desactivada (100%)",
        offCaption: "Cargar normalmente hasta el 100%.",
        limitFormat: "Parar al %d%%",
        hardwareLimitFormat: "Límite SMC: %d%%",
        pausedStatusFormat: "Protegida al %d%% · Carga en pausa (%d%%)",
        chargingTowardFormat: "Cargando hasta el %d%% (actual %d%%)",
        onBatteryStatusFormat: "Con batería (%d%%) · Límite %d%%",
        fullChargeStatus: "Cargando normalmente al 100%",
        topUpOnceButton: "Cargar al 100% una vez",
        topUpActiveBadge: "100% una vez",
        resumeLimitButton: "Reanudar límite",
        helperRequired: "Permite Vorssaint Helper en Ítems de inicio para aplicar el límite de carga.",
        authorizeButton: "Permitir",
        openLoginItemsButton: "Abrir Ítems de inicio",
        repairButton: "Reparar",
        unsupportedText: "Tu Mac no permite limitar la carga por hardware.",
        hardwareUnsupportedHint: "Requiere batería interna de MacBook y SMC compatible"
    )

    static let sk = BatteryProtectionFeatureStrings(
        title: "Ochrana batérie",
        hubDescription: "Zastavte nabíjanie na zvolenom limite (predvolene 90%) a chráňte batériu MacBooku pri trvalom napájaní",
        description: "Dlhodobé udržiavanie batérie na 100% nabití môže skrátiť jej životnosť. Vyberte možnosť nižšie na ochranu batérie.",
        enableLabel: "Ochrana batérie",
        balancedTitle: "Vyvážená (zastaviť na 90%)",
        balancedCaption: "Moja batéria sa prestane nabíjať po dosiahnutí 90%.",
        maximumTitle: "Maximálna (zastaviť na 80%)",
        maximumCaption: "Zastaví nabíjanie na 80% pre najdlhšiu životnosť.",
        customTitle: "Vlastná",
        customCaption: "Nastavte vlastný limit nabíjania od 60% do 95%.",
        offTitle: "Vypnutá (100%)",
        offCaption: "Nabíjať bežne do 100%.",
        limitFormat: "Zastaviť na %d%%",
        hardwareLimitFormat: "Limit SMC: %d%%",
        pausedStatusFormat: "Chránené na %d%% · Nabíjanie pozastavené (%d%%)",
        chargingTowardFormat: "Nabíjanie do %d%% (aktuálne %d%%)",
        onBatteryStatusFormat: "Na batériu (%d%%) · Zastaví sa na %d%%",
        fullChargeStatus: "Bežné nabíjanie na 100%",
        topUpOnceButton: "Nabiť raz na 100%",
        topUpActiveBadge: "Raz 100%",
        resumeLimitButton: "Obnoviť limit",
        helperRequired: "Povoľte Vorssaint Helper v Položkách prihlásenia na nastavenie limitu nabíjania.",
        authorizeButton: "Povoliť",
        openLoginItemsButton: "Otvoriť Položky prihlásenia",
        repairButton: "Opraviť",
        unsupportedText: "Tento Mac nepodporuje hardvérový limit nabíjania.",
        hardwareUnsupportedHint: "Vyžaduje internú batériu MacBooku a podporovaný SMC"
    )

    static let de = BatteryProtectionFeatureStrings(
        title: "Batterieschutz",
        hubDescription: "Laden beim gewählten Limit (Standard 90%) beenden, um den Akku am Netzteil zu schonen",
        description: "Das dauerhafte Halten bei 100% Ladung kann die Lebensdauer verkürzen. Wähle eine Option aus, um den Akku länger zu schützen.",
        enableLabel: "Batterieschutz",
        balancedTitle: "Ausgewogen (Stopp bei 90%)",
        balancedCaption: "Der Akku stoppt den Ladevorgang bei 90%.",
        maximumTitle: "Maximal (Stopp bei 80%)",
        maximumCaption: "Stoppt das Laden bei 80% für maximale Lebensdauer.",
        customTitle: "Benutzerdefiniert",
        customCaption: "Lege ein Ladelimit zwischen 60% und 95% fest.",
        offTitle: "Aus (100%)",
        offCaption: "Normal bis 100% laden.",
        limitFormat: "Stopp bei %d%%",
        hardwareLimitFormat: "SMC-Limit: %d%%",
        pausedStatusFormat: "Geschützt bei %d%% · Laden pausiert bei %d%%",
        chargingTowardFormat: "Lädt bis %d%% Limit (aktuell %d%%)",
        onBatteryStatusFormat: "Akkubetrieb (%d%%) · Stoppt bei %d%%",
        fullChargeStatus: "Lädt normal bis 100%",
        topUpOnceButton: "Einmal auf 100% laden",
        topUpActiveBadge: "Einmal 100%",
        resumeLimitButton: "Limit fortsetzen",
        helperRequired: "Erlaube Vorssaint Helper in den Anmeldeobjekten, um das Ladelimit zu steuern.",
        authorizeButton: "Erlauben",
        openLoginItemsButton: "Anmeldeobjekte öffnen",
        repairButton: "Reparieren",
        unsupportedText: "Dieser Mac unterstützt kein steuerbares Ladelimit.",
        hardwareUnsupportedHint: "Erfordert internen MacBook-Akku und unterstützten SMC"
    )

    static let fr = BatteryProtectionFeatureStrings(
        title: "Protection de la batterie",
        hubDescription: "Arrêtez la charge à votre seuil choisi (90% par défaut) pour préserver la batterie sur secteur",
        description: "Maintenir la batterie chargée à 100% longtemps peut réduire sa durée de vie. Choisissez une option ci-dessous pour la protéger.",
        enableLabel: "Protection de la batterie",
        balancedTitle: "Équilibrée (arrêt à 90%)",
        balancedCaption: "La batterie s’arrêtera de charger à 90%.",
        maximumTitle: "Maximale (arrêt à 80%)",
        maximumCaption: "Arrête la charge à 80% pour une durée de vie maximale.",
        customTitle: "Personnalisée",
        customCaption: "Définissez un seuil de charge entre 60% et 95%.",
        offTitle: "Désactivée (100%)",
        offCaption: "Charger normalement jusqu’à 100%.",
        limitFormat: "Arrêt à %d%%",
        hardwareLimitFormat: "Limite SMC\u{00A0}: %d%%",
        pausedStatusFormat: "Protégée à %d%% · Charge en pause à %d%%",
        chargingTowardFormat: "Charge jusqu’à %d%% (actuel\u{00A0}: %d%%)",
        onBatteryStatusFormat: "Sur batterie (%d%%) · Arrêt prévu à %d%%",
        fullChargeStatus: "Charge normale jusqu’à 100%",
        topUpOnceButton: "Charger à 100% une fois",
        topUpActiveBadge: "100% une fois",
        resumeLimitButton: "Reprendre la limite",
        helperRequired: "Autorisez Vorssaint Helper dans Ouverture pour appliquer la limite matérielle.",
        authorizeButton: "Autoriser",
        openLoginItemsButton: "Ouvrir Ouverture",
        repairButton: "Réparer",
        unsupportedText: "Ce Mac ne permet pas de limiter la charge matériellement.",
        hardwareUnsupportedHint: "Nécessite une batterie interne de MacBook et un SMC compatible"
    )

    static let it = BatteryProtectionFeatureStrings(
        title: "Protezione batteria",
        hubDescription: "Interrompi la ricarica al limite scelto (predefinito 90%) per ridurre l’usura della batteria collegata",
        description: "Tenere la batteria al 100% a lungo può ridurne la durata. Scegli un’opzione qui sotto per proteggerla più a lungo.",
        enableLabel: "Protezione batteria",
        balancedTitle: "Bilanciata (stop al 90%)",
        balancedCaption: "La batteria smetterà di caricarsi al raggiungimento del 90%.",
        maximumTitle: "Massima (stop all’80%)",
        maximumCaption: "Interrompe la ricarica all’80% per la massima durata.",
        customTitle: "Personalizzata",
        customCaption: "Imposta un limite di ricarica tra 60% e 95%.",
        offTitle: "Disattivata (100%)",
        offCaption: "Carica normalmente fino al 100%.",
        limitFormat: "Stop al %d%%",
        hardwareLimitFormat: "Limite SMC: %d%%",
        pausedStatusFormat: "Protetta al %d%% · Ricarica in pausa (%d%%)",
        chargingTowardFormat: "Ricarica fino al %d%% (attuale %d%%)",
        onBatteryStatusFormat: "A batteria (%d%%) · Stop al %d%%",
        fullChargeStatus: "Ricarica normale fino al 100%",
        topUpOnceButton: "Carica al 100% una volta",
        topUpActiveBadge: "100% una volta",
        resumeLimitButton: "Riprendi limite",
        helperRequired: "Consenti Vorssaint Helper in Elementi di login per applicare il limite.",
        authorizeButton: "Consenti",
        openLoginItemsButton: "Apri Elementi di login",
        repairButton: "Ripara",
        unsupportedText: "Questo Mac non supporta limiti hardware di ricarica.",
        hardwareUnsupportedHint: "Richiede una batteria interna MacBook e SMC compatibile"
    )

    static let ja = BatteryProtectionFeatureStrings(
        title: "バッテリー保護",
        hubDescription: "電源接続時のバッテリー劣化を抑えるため、指定した上限（既定 90%）で充電を停止します",
        description: "バッテリーを長時間 100% のまま保つと寿命が短くなることがあります。下のオプションから選択してバッテリーを保護しましょう。",
        enableLabel: "バッテリー保護",
        balancedTitle: "バランス（90% で停止）",
        balancedCaption: "バッテリーが 90% に達すると充電を停止します。",
        maximumTitle: "最大保護（80% で停止）",
        maximumCaption: "寿命を最大限に延ばすため 80% で充電を停止します。",
        customTitle: "カスタム",
        customCaption: "60% から 95% の間で充電上限を設定します。",
        offTitle: "オフ（100%）",
        offCaption: "通常どおり 100% まで充電します。",
        limitFormat: "%d%% で停止",
        hardwareLimitFormat: "SMC 上限: %d%%",
        pausedStatusFormat: "%d%% 保護有効 · %d%% で充電停止中",
        chargingTowardFormat: "%d%% まで充電中（現在 %d%%）",
        onBatteryStatusFormat: "バッテリー駆動中（%d%%） · 上限 %d%%",
        fullChargeStatus: "通常どおり 100% まで充電中",
        topUpOnceButton: "今回のみ 100% まで充電",
        topUpActiveBadge: "1回のみ 100%",
        resumeLimitButton: "上限を再開",
        helperRequired: "ハードウェアの充電上限を適用するには、ログイン項目で Vorssaint Helper を許可してください。",
        authorizeButton: "許可",
        openLoginItemsButton: "ログイン項目を開く",
        repairButton: "修復",
        unsupportedText: "この Mac は充電上限の制御に対応していません。",
        hardwareUnsupportedHint: "MacBook 内蔵バッテリーと対応 SMC が必要です"
    )

    static let ko = BatteryProtectionFeatureStrings(
        title: "배터리 보호",
        hubDescription: "전원을 연결한 상태에서 배터리 수명 저하를 줄이기 위해 지정한 한도(기본 90%)에서 충전을 중지합니다",
        description: "배터리를 오랫동안 100% 충전 상태로 유지하면 수명이 단축될 수 있습니다. 아래 옵션을 선택해 배터리를 보호하세요.",
        enableLabel: "배터리 보호",
        balancedTitle: "균형 보호 (90%에서 중지)",
        balancedCaption: "배터리가 90%에 도달하면 충전을 중지합니다.",
        maximumTitle: "최대 보호 (80%에서 중지)",
        maximumCaption: "배터리 수명을 최대로 늘리기 위해 80%에서 충전을 중지합니다.",
        customTitle: "사용자 지정",
        customCaption: "60%~95% 범위에서 충전 제한을 직접 설정합니다.",
        offTitle: "꺼짐 (100%)",
        offCaption: "일반적으로 100%까지 충전합니다.",
        limitFormat: "%d%%에서 중지",
        hardwareLimitFormat: "SMC 제한: %d%%",
        pausedStatusFormat: "%d%% 보호됨 · %d%%에서 충전 일시 중지",
        chargingTowardFormat: "%d%% 한도까지 충전 중 (현재 %d%%)",
        onBatteryStatusFormat: "배터리 사용 중 (%d%%) · %d%%에서 중지",
        fullChargeStatus: "일반 100% 충전 사용 중",
        topUpOnceButton: "한 번 100%까지 충전",
        topUpActiveBadge: "1회 100%",
        resumeLimitButton: "제한 다시 사용",
        helperRequired: "충전 제한을 적용하려면 로그인 항목에서 Vorssaint Helper를 허용하세요.",
        authorizeButton: "허용",
        openLoginItemsButton: "로그인 항목 열기",
        repairButton: "복구",
        unsupportedText: "이 Mac에서는 하드웨어 충전 제한을 지원하지 않습니다.",
        hardwareUnsupportedHint: "MacBook 내장 배터리 및 지원되는 SMC 필요"
    )

    static let uk = BatteryProtectionFeatureStrings(
        title: "Захист акумулятора",
        hubDescription: "Зупиняйте заряджання на вибраній межі (типово 90%), щоб зменшити знос батареї MacBook",
        description: "Тривале утримання заряду на рівні 100% може скоротити ресурс акумулятора. Виберіть варіант нижче, щоб захистити батарею.",
        enableLabel: "Захист акумулятора",
        balancedTitle: "Збалансований (стоп на 90%)",
        balancedCaption: "Акумулятор припинить заряджатися після досягнення 90%.",
        maximumTitle: "Максимальний (стоп на 80%)",
        maximumCaption: "Зупиняє заряджання на 80% для максимального ресурсу.",
        customTitle: "Власний",
        customCaption: "Встановіть власну межу заряджання від 60% до 95%.",
        offTitle: "Вимкнено (100%)",
        offCaption: "Заряджати як зазвичай до 100%.",
        limitFormat: "Стоп на %d%%",
        hardwareLimitFormat: "Межа SMC: %d%%",
        pausedStatusFormat: "Захист %d%% · Заряджання призупинено (%d%%)",
        chargingTowardFormat: "Заряджання до %d%% (зараз %d%%)",
        onBatteryStatusFormat: "Від батареї (%d%%) · Межа %d%%",
        fullChargeStatus: "Звичайне заряджання до 100%",
        topUpOnceButton: "Зарядити до 100% один раз",
        topUpActiveBadge: "До 100% раз",
        resumeLimitButton: "Відновити межу",
        helperRequired: "Дозвольте Vorssaint Helper в об’єктах входу, щоб керувати межею заряджання.",
        authorizeButton: "Дозволити",
        openLoginItemsButton: "Відкрити об’єкти входу",
        repairButton: "Відновити",
        unsupportedText: "Цей Mac не підтримує апаратне обмеження заряджання.",
        hardwareUnsupportedHint: "Потрібен внутрішній акумулятор MacBook і сумісний SMC"
    )

    static let zhHans = BatteryProtectionFeatureStrings(
        title: "电池保护",
        hubDescription: "在所选电量上限（默认 90%）停止充电，减少长期插电对 MacBook 电池的损耗",
        description: "长期将电池保持在 100% 满电状态会缩短电池寿命。请选择以下选项以保护电池并延长使用寿命。",
        enableLabel: "电池保护",
        balancedTitle: "均衡保护（充至 90% 停止）",
        balancedCaption: "电量达到 90% 时将停止充电。",
        maximumTitle: "最大保护（充至 80% 停止）",
        maximumCaption: "充至 80% 时停止充电，最大程度延长电池寿命。",
        customTitle: "自定义",
        customCaption: "在 60% 到 95% 之间自定义充电上限。",
        offTitle: "关闭（100%）",
        offCaption: "按常规充至 100%。",
        limitFormat: "在 %d%% 停止",
        hardwareLimitFormat: "SMC 上限: %d%%",
        pausedStatusFormat: "已在 %d%% 保护 · 当前 %d%% 暂停充电",
        chargingTowardFormat: "正在充向 %d%% 上限（当前 %d%%）",
        onBatteryStatusFormat: "使用电池（%d%%）· 将在 %d%% 停止",
        fullChargeStatus: "正在按常规充至 100%",
        topUpOnceButton: "本次充至 100%",
        topUpActiveBadge: "单次 100%",
        resumeLimitButton: "恢复上限",
        helperRequired: "请在登录项中允许 Vorssaint Helper 以控制硬件充电上限。",
        authorizeButton: "允许",
        openLoginItemsButton: "打开登录项",
        repairButton: "修复",
        unsupportedText: "此 Mac 不支持可控充电上限。",
        hardwareUnsupportedHint: "需要 MacBook 内置电池及受支持的 SMC"
    )

    static let zhTW = BatteryProtectionFeatureStrings(
        title: "電池保護",
        hubDescription: "在選定電量上限（預設 90%）停止充電，降低長期插電對 MacBook 電池的損耗",
        description: "長期將電池維持在 100% 滿電狀態可能會縮短使用壽命。請選擇下方選項以保護電池並延長壽命。",
        enableLabel: "電池保護",
        balancedTitle: "均衡保護（充至 90% 停止）",
        balancedCaption: "電量達到 90% 時將停止充電。",
        maximumTitle: "最大保護（充至 80% 停止）",
        maximumCaption: "充至 80% 時停止充電，提供最長電池壽命。",
        customTitle: "自訂",
        customCaption: "設定 60% 至 95% 的自訂充電上限。",
        offTitle: "關閉（100%）",
        offCaption: "照常充電至 100%。",
        limitFormat: "於 %d%% 停止",
        hardwareLimitFormat: "SMC 上限: %d%%",
        pausedStatusFormat: "已於 %d%% 保護 · 目前 %d%% 暫停充電",
        chargingTowardFormat: "正在充至 %d%% 上限（目前 %d%%）",
        onBatteryStatusFormat: "使用電池（%d%%）· 將於 %d%% 停止",
        fullChargeStatus: "正照常充電至 100%",
        topUpOnceButton: "這次充至 100%",
        topUpActiveBadge: "單次 100%",
        resumeLimitButton: "恢復上限",
        helperRequired: "請在登入項目中允許 Vorssaint Helper 以套用硬體充電上限。",
        authorizeButton: "允許",
        openLoginItemsButton: "打開登入項目",
        repairButton: "修復",
        unsupportedText: "此 Mac 不支援可控的充電上限。",
        hardwareUnsupportedHint: "需要 MacBook 內建電池與支援的 SMC"
    )

    static let zhHK = BatteryProtectionFeatureStrings(
        title: "電池保護",
        hubDescription: "喺選定電量上限（預設 90%）停止充電，減少長期插電對 MacBook 電池嘅損耗",
        description: "長時間將電池維持喺 100% 滿電狀態會縮短電池壽命。請揀選以下選項去保護電池同延長壽命。",
        enableLabel: "電池保護",
        balancedTitle: "均衡保護（充至 90% 停止）",
        balancedCaption: "電量到達 90% 時會停止充電。",
        maximumTitle: "最大保護（充至 80% 停止）",
        maximumCaption: "充至 80% 時停止充電，最大程度延長壽命。",
        customTitle: "自訂",
        customCaption: "喺 60% 至 95% 之間設定自訂充電上限。",
        offTitle: "關閉（100%）",
        offCaption: "如常充電至 100%。",
        limitFormat: "喺 %d%% 停止",
        hardwareLimitFormat: "SMC 上限: %d%%",
        pausedStatusFormat: "已於 %d%% 保護 · 現時 %d%% 暫停充電",
        chargingTowardFormat: "正充向 %d%% 上限（現時 %d%%）",
        onBatteryStatusFormat: "用緊電池（%d%%）· 會喺 %d%% 停止",
        fullChargeStatus: "正如常充電至 100%",
        topUpOnceButton: "今次充至 100%",
        topUpActiveBadge: "單次 100%",
        resumeLimitButton: "恢復上限",
        helperRequired: "請喺登入項目中允許 Vorssaint Helper 以控制硬件充電上限。",
        authorizeButton: "允許",
        openLoginItemsButton: "打開登入項目",
        repairButton: "修復",
        unsupportedText: "呢部 Mac 唔支援可控充電上限。",
        hardwareUnsupportedHint: "需要 MacBook 內置電池同埋支援嘅 SMC"
    )
}
