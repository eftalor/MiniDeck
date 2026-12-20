# MiniDeck: רשימת עבודה מסקירת הקוד

מקור: סקירת קוד של מפתח Swift בכיר מ־2026-12-20, על הקוד ב־`d09f0ba`. מספרי השורות מתייחסים ל־`d09f0ba`.

מקרא:
- `[ ]` פתוח.
- `[x]` תוקן. ליד הסעיף מופיע הקומיט.
- `[-]` דולג. ליד הסעיף מופיעה הסיבה.
- ★ אחד מחמשת התיקונים החשובים בסקירה (סעיף 7). אותם מטפלים ראשונים.

סדר העבודה: קודם ★1 עד ★5, אחר כך החמורים שנשארו, אחר כך בינוני ונמוך. כל סעיף בקומיט נפרד.
אחרי כל תיקון `swift build` חייב לעבור.

**מצב (2026-12-20):** 24 סעיפים תוקנו, כולל כל החמורים וכל חמשת ה־★. 16 דולגו, כל אחד עם סיבה. כל הסעיפים שדולגו
דורשים החלטת תכנון, refactor, או בדיקה בהרצה מול Music.app. שום דבר מהם לא נבדק בהרצה. מה שנבדק אוטומטית:
`swift build` ו־`swift run core-checks`.

---

## חמור

- [x] **C1 ★1. הווליום של Music נשאר על 1 אם `cue` נקטע.** (`c7aef19`)
  `MusicBridge.swift:286-306`, `main.swift:192-196`, `PlayerModel.swift:107`.
  `cue` מוריד את הווליום ל־1 ומשחזר אותו רק בסוף הסקריפט. Quit של MiniDeck באמצע (ברירת המחדל היא לסגור גם את
  Music) משאיר את Music על 1, ו־`ensureAudible()` לא מתקן את זה, כי הוא בודק רק `volume < 1`.
  תיקון: לשמור את הווליום ב־UserDefaults לפני ההורדה. לשחזר כש־Music עולה, ב־Quit ואחרי `cue` שנכשל.
  - **בוצע:**
    - לפני הסקריפט, `cue` קורא את הווליום ושומר אותו ב־`volumeToRestore`. המפתח נמחק רק כשהסקריפט הסתיים.
    - `restoreSavedVolume` מחזיר את הערך השמור רק אם Music עדיין על 1 או פחות. הוא רץ אחרי `cue` שלא הסתיים,
      כש־Music מוכן אחרי הפעלה, כש־Music עונה שוב, וכש־`poll` רואה ש־Music עלה.
    - ב־Quit בזמן `cue` נשלחים Pause ו־`set sound volume` כ־raw Apple Events, עם timeout של 2 שניות לכל אחד.
  - **לא נבדק בהרצה:** את ה־object specifier של `set sound volume` (`core/setd`, `pVol`) בניתי ידנית. אם Music
    דוחה אותו, השחזור קורה בהפעלה הבאה של Music.

- [x] **C2 ★2. AppleScript מפעיל את Music מחדש, עם חלון.** (`2af9b42`)
  `PlayerModel.swift:616-620` (`toggleShuffle`), `:631-638` (`seek`), `:443-456` (race ב־`poll`), כל הסקריפטים
  ב־`MusicBridge.swift`.
  `seek` ו־`toggleShuffle` לא עוברים דרך `withMusic`. גרירת פס ההתקדמות כש־Music סגור, ובחלון מוצג השיר השמור,
  פותחת את Music בחזית. גם סקריפט שממתין בתור אחרי ש־Music נסגר מפעיל אותו מחדש.
  תיקון: שתי הפעולות יעברו דרך `withMusic`. בכל סקריפט תהיה שורת פתיחה
  `if application "Music" is not running then return ""`.
  - **בוצע:**
    - הבדיקה נוספה לכל סקריפט: status, artwork, playlists, tracks, `cue`, קריאת הווליום ו־`command`.
    - `status` מחזיר nil על תשובה ריקה. אם בזמן הזה Music כבר לא רץ, `poll` לא מציג שגיאה.
    - `toggleShuffle` ו־`seek` עוברים דרך `withMusic`.
    - `seek` בזמן שהשיר השמור מוצג ועוד לא נטען מעדכן את נקודת ה־resume, בלי להפעיל את Music.
  - **נשאר:** אם Music נסגר באמצע הלולאה של `cue`, שורות השחזור בסוף הסקריפט עלולות להפעיל אותו מחדש. זה נדיר
    ודורש בדיקה בהרצה (ראו M11 ו־R10).

- [x] **C3 ★4. Fallback כפול באירועי transport.** (`71f599a`)
  `MusicBridge.swift:343-354`.
  אחרי timeout (‎-1712) נשלח גם AppleScript, אבל האירוע המקורי כבר בתור של Music. התוצאה: `playpause` פעמיים,
  שזה כמו כלום, ו־`next` שמדלג שני שירים.
  תיקון: לשלוח fallback רק כשהאירוע לא נמסר או לא נתמך.
  - **בוצע:**
    - timeout נרשם ביומן, בלי שליחה חוזרת.
    - תשובת `errn` מפעילה fallback רק על ‎-1708 או ‎-1717 (אין handler). קודים אחרים רק נרשמים.
    - שגיאת שליחה אחרת, למשל ‎-600 או ‎-609, עדיין מפעילה fallback. אחרי C2, ה־fallback לא מפעיל Music סגור.

## בינוני

- [x] **M1 ★5. ה־spinner נסגר לפי שעון של 25 שניות, לא לפי סיום ה־`cue`.** (`f6b12ed`)
  `PlayerModel.swift:342-348`.
  אחרי שהשעון סוגר את ה־spinner, `apply()` מציג את השירים שהלולאה מדלגת עליהם, וכפתורי ה־transport שולחים
  אירועים באמצע הלולאה.
  תיקון: `cueInProgress` מפורש. השעון לא סוגר את ה־spinner בזמן `cue`, ולחיצות Next/Previous נכנסות לתור עד הסוף.
  - **בוצע:**
    - את `cueInProgress` הוספתי ב־C1. בזמן `cue` השעון של 25 שניות לא נוגע ב־spinner. ה־`cue` סוגר אותו בעצמו
      בסיום, אחרי 90 שניות לכל היותר.
    - Next/Previous בזמן טעינה נכנסים לתור `afterLoading` ורצים כשה־spinner נסגר. Play כבר עבד כך
      (`playAfterLoading`).
    - `resume()` שלא מוצא שיר שמור סוגר עכשיו את ה־spinner. אחרת, בלי השעון, ה־spinner היה יכול להישאר.

- [x] **M2 ★3. דליפת `NSAppleScript`: ה־cache לפי טקסט המקור, בלי גבול.** (`121e4fe`)
  `MusicBridge.swift:53-61`, `:361-376`.
  `seek`, `setVolume`, `play(playlist)` ו־`cue` מקמפלים סקריפט חדש בכל ערך ושומרים אותו לתמיד. גם כשל בקומפילציה
  נשמר ב־cache ולא נרשם ביומן.
  תיקון: רק סקריפטים קבועים נשמרים ב־cache. כשל בקומפילציה נרשם ביומן ולא נשמר.
  - **בוצע:** פרמטר `cacheable` ל־`execute`, `run` ו־`command`. הוא `false` עבור `setVolume`, `seek`,
    `play(playlist)`, `cue` ושחזור הווליום. כשל בקומפילציה נרשם ביומן ולא נשמר.
  - **לא בוצע:** מעבר ל־raw Apple Events עבור volume ו־position. זה דורש בדיקה מול Music, ו־`cacheable` כבר עוצר
    את הדליפה.

- [x] **M3. `next()`/`previous()` לא מאפסים את `resumePending`.** (`fe0ec31`)
  `PlayerModel.swift:607-621`, `:600`, `:194`.
  Next ואחריו Play חוזר לשיר השמור. כל עוד הדגל דלוק, `saveResumePoint` לא שומר כלום.
  - **בוצע:** שתי הפעולות מאפסות את הדגל, כמו `play(playlist)`. בזמן טעינה הן נכנסות קודם לתור (M1), ושם ה־resume
    כבר איפס אותו.

- [x] **M4. `Fuzzy.match` מחזיר false negatives** (אין backtracking). (`41de7b5`)
  `PlayerModel.swift:661-676`. דוגמה: `match("cak", "Classic Rock Anthems")` מחזיר `nil`.
  - **בוצע:** במקום ה־walk החמדני יש DP של אותיות השאילתה × אותיות השם, עם אותה פונקציית ניקוד. הקנס על פער רווי
    ב־3, ולכן מספיק מקסימום רץ, והסיבוכיות היא O(q·t). ה־DP מוצא תמיד את הניקוד המקסימלי. נוספו בדיקות ל־"cak"
    ול־run מול אותיות מפוזרות.

- [x] **M5. אין בדיקות בכלל.** (`1336f83`)
  `Package.swift`.
  ב־Command Line Tools אין XCTest, ו־Swift Testing מבוסס macros. החלופה: executable target בשם `core-checks` מעל
  library קטנה (`MiniDeckCore`), שרץ ב־`swift run core-checks`.
  - **בוצע:** `Sources/MiniDeckCore` מכיל את `PlayerState`, `TrackInfo`, `QueueTrack`, `Fuzzy`, את הפרסור של
    `status` ו־`tracks` (`MusicParse`), ואת `Placement.anchored`. `Sources/CoreChecks` כולל 41 בדיקות, ועם M4
    עכשיו 43: Fuzzy (כולל ß ו־ﬁ), status (מלא, stopped, פסיק עשרוני, שדות חסרים, ריק), tracks (ספירות לא תואמות),
    ו־anchored בארבע הפינות. `swift run core-checks` יוצא עם 1 כשבדיקה נכשלת. `swift test` מחזיר "no tests found",
    כי אין test target.
  - **לא בוצע:** `protocol MusicControlling` ו־fake bridge ל־`PlayerModel`. זה refactor גדול יותר, ראו R2.

- [x] **M6. אין טיפול בהרשאת Automation (‎-1743).** (`7dc76e2`)
  `MusicBridge.swift:64-71`, `PlayerModel.swift:460-462`.
  החסימה מוצגת כ־"Can't read Music's status" הגנרי. מכיוון שהחתימה היא ad-hoc, ההרשאה עלולה ללכת לאיבוד בכל עדכון.
  - **בוצע:**
    - ‎-1743 ב־`execute` קורא ל־`onAutomationDenied`, וזה מדליק את `automationDenied` במודל.
    - בנגן המלא מוצג כפתור כתום שפותח את Privacy & Security > Automation. ב־strip מוצגת הודעה מתאימה במקום
      ההודעה הגנרית.
    - status שמצליח מכבה את הדגל.
  - **לא נבדק בהרצה:** כדי לבדוק צריך לבטל את ההרשאה ב־System Settings.

- [x] **M7. Tooltip שנתקע על המסך.** (`64a7258`)
  `Tooltip.swift:44-63`, `:82-89`, `PlayerView.swift:433`.
  הטקסט של `VolumeButton` משתנה עם הווליום, ולכן `hide(text)` לא תואם ל־`self.text`. בנוסף, ה־local monitor לא
  רואה לחיצות באפליקציות אחרות.
  - **בוצע:**
    - `.tip(text, id:)`: ההתאמה היא לפי `owner`, כלומר ה־id, או הטקסט כשאין id. לווליום, ל־mute, לכפתורי ה־toggle,
      לכפתורי הפינה ולרמזורים יש id קבוע.
    - נוסף global monitor ללחיצות ולגלילה באפליקציות אחרות. מקלדת באפליקציות אחרות דורשת הרשאת Accessibility,
      ולכן היא לא כלולה.
  - **לא נבדק בהרצה:** צריך עכבר ומסך פתוח.

- [x] **M8. `DragArea` ו־`Marquee` משתמשים ב־`toolTip` של AppKit** (סותר את הכלל ב־CLAUDE.md). (`ad2dc51`)
  `Marquee.swift:22`, `:203`.
  - **בוצע:**
    - ל־`DragAreaView` יש `help` ו־tracking area משלו, והוא מציג את הטיפ דרך `Tooltip.shared` עם owner לפי ה־view.
    - `MarqueeView` משתמש באותו tracking area, דרך `super`, במקום tracking area נפרד.
    - `toolTip` של AppKit הוסר.
  - **לא נבדק בהרצה:** צריך hover אמיתי על ה־strip.

- [x] **M9. בורר הפלייליסטים: הבחירה קופצת לשורה שמתחת לעכבר כשהרשימה נגללת מהמקלדת.** (`43742ad`)
  `PlayerView.swift:515`.
  - **בוצע:** `PlaylistPicker.hovered(i)` משנה את הבחירה רק אם `NSEvent.mouseLocation` השתנה מאז ה־hover הקודם.
    המיקום נשמר גם בפתיחת הבורר ובכל תזוזה מהמקלדת. הבחירה מוצבת רק כשהיא שונה (חלק מ־L6).

- [x] **M10. `SearchField` מפעיל את MiniDeck ולא מחזיר את הפוקוס בסגירה.** (`2093e9c`)
  `PlayerView.swift:662-666`.
  - **בוצע:**
    - בפתיחה `PlaylistPicker` שומר את `frontmostApplication`.
    - `picker.close()` מחזיר אליה את הפוקוס, אבל רק בסגירה מתוך MiniDeck (בחירת פלייליסט או Esc) ורק אם MiniDeck
      עדיין פעילה.
    - בסגירה בגלל לחיצה מחוץ לבורר הפוקוס לא מוחזר, כי הלחיצה כבר קבעה מי האפליקציה הפעילה.
  - **לא נבדק בהרצה.**

- [-] **M11. `cue` חוסם את התור הסדרתי עד 90 שניות, וה־transport עוקף אותו.**
  `MusicBridge.swift:284`, `:334`.
  - **דולג (שינוי ארכיטקטורה):** החלק הדחוף, transport שמתערבב בלולאה, נפתר ב־M1. כפתורי ה־transport נכנסים לתור
    עד סוף ה־`cue`. לשחרר את התור בין צעדים אפשר רק אם הלולאה תעבור ל־Swift (R10), וצריך לבדוק את זה מול Music
    אמיתי (תזמון הדילוגים, ~0.35 שניות לשיר).

## נמוך

- [x] **L1. `ArtCache.pruneIfNeeded`: המונה מתאפס בכל הפעלה,** ולכן התקרה של 50 MB אולי לא נאכפת אף פעם. (`e30ba17`)
  `Cache.swift:89-94`. באותו קובץ: `resourceValues` בתוך ה־comparator של `sort` (`Cache.swift:105`).
  - **בוצע:**
    - `ArtCache.pruneSoon()` רץ פעם אחת בכל הפעלה (מ־`start()`), על `Cache.io`.
    - התאריך והגודל של כל קובץ נקראים פעם אחת, ורק אחר כך יש מיון.
- [x] **L2. ספרייה בלי פלייליסטים: `playlistsFresh` לא הופך ל־true,** וכל `poll()` מריץ סקריפט של 15 שניות. (`5bf7238`)
  `PlayerModel.swift:453`, `:562`.
  - **בוצע:** אחרי תשובה ריקה, `poll` מבקש שוב רק אחרי דקה (`playlistsRetryAt`). Refresh ופתיחת הבורר עדיין
    מבקשים מיד.
- [x] **L3. `fetchOnlineArtwork`: אין בדיקה של HTTP status, ותוצאה שלילית לא נשמרת.** (`9704988`)
  `PlayerModel.swift:491-508`.
  - **בוצע:**
    - שתי הבקשות דורשות HTTP 200.
    - "אין התאמה" אמיתית, כלומר HTTP 200 בלי תוצאות, נשמרת ב־`noOnlineArt` עד ההפעלה הבאה.
    - כשל רשת לא נשמר, ולכן הוא ינוסה שוב.
- [x] **L4. `cue` עם `trackID` ריק מחזיר `"queue"` שגוי.** (`16c7035`)
  `MusicBridge.swift:246`, `:257`.
  - **בוצע:** אם אחרי הסינון ל־hex ה־ID ריק, `cue` מחזיר `"failed"` בלי להריץ סקריפט.
- [-] **L5. `currentTrackIndex` מסמן את המופע הראשון של שיר שמופיע פעמיים.**
  `PlayerModel.swift:43-45`.
  - **דולג (צריך החלטה ובדיקה מול Music):** כדי לדעת איזה מופע מתנגן צריך לבקש מ־Music את `index of current track`.
    זה שדה חדש ב־status, וצריך לבדוק שהוא תקף גם כשמנגנים מחוץ לפלייליסט ובזמן shuffle. ההשפעה: הדגשה במקום הלא נכון
    ברשימה, רק בשיר כפול.
- [x] **L6. churn של `objectWillChange`: השמות `@Published` בלי שינוי בערך.** (`1bdf029`)
  `PlayerModel.swift:445`, `:465`, `main.swift:73`, `PlayerView.swift:515`.
  - **בוצע:** `PlayerModel.setIfChanged(\.x, value)` משמש עכשיו ל־`running`, `errorText`, `musicBlocked`,
    `automationDenied` ו־`windowVisible`. את `picker.selection` טיפלתי ב־M9.
- [x] **L7. `onResponsiveChange` נכתב ב־main ונקרא ב־`queue`, בלי סנכרון.** (`44f375d`)
  `MusicBridge.swift:46`, `:68`, `PlayerModel.swift:333`.
  - **בוצע:** שני ה־callbacks, `onResponsiveChange` ו־`onAutomationDenied` מ־M6, הם עכשיו `private`. הם נקבעים דרך
    `setCallbacks`, שכותב אותם ב־`queue`, לפני כל סקריפט שנכנס לתור אחריו.
  - **לא בוצע:** הפיכת ה־bridge ל־`actor`, ראו R11.
- [x] **L8. שום דבר לא אוכף ש־`cache` ו־`unresponsive` נגישים רק מ־`queue`** (`dispatchPrecondition`). (`7c8ff8b`)
  `MusicBridge.swift:53`.
  - **בוצע:** `dispatchPrecondition(condition: .onQueue(queue))` בתחילת `execute`. הבדיקה פעילה גם ב־release,
    כמו `precondition`, אבל זולה. בדקתי בקוד שכל הקריאות ל־`execute` עוברות דרך `queue.async`.
- [x] **L9. `Cache.dir()` קורא ל־`createDirectory` בכל קריאה.** (`e2ddb43`)
  `Cache.swift:14-18`.
  - **בוצע:** `Cache.artDir`, `tracksDir` ו־`rootDir` הם `static let`, ולכן התיקייה נוצרת פעם אחת בכל הפעלה.
    `static let` בטוח לשימוש מכמה threads. מי שמוחק את התיקייה בזמן ריצה מאבד כתיבות ל־cache עד ההפעלה הבאה,
    וזה לא מזיק.
- [x] **L10. `ArtCache.store` שומר קודם ב־`NSCache` את התמונה המקורית, בגודל מלא.** (`653aa10`)
  `Cache.swift:63`.
  - **בוצע:** בזיכרון נשמרת רק הגרסה המוקטנת (600 px), אחרי שה־JPEG נכתב. התמונה המלאה ממשיכה להיות מוצגת מהמודל
    ולא נשמרת ב־cache.
- [x] **L11. ללוג אין רוטציה.** (`2a2087a`)
  `Log.swift:12-21`.
  - **בוצע:** הגודל נבדק בכתיבה הראשונה ואחר כך כל 200 שורות. מעל 1 MB הקובץ עובר ל־`MiniDeck.log.1`, ובמקומו נפתח
    קובץ חדש.
  - **לא בוצע:** `FileHandle` שנשאר פתוח. הרווח קטן, ופתיחה לכל שורה שורדת מחיקה או רוטציה מבחוץ.
- [x] **L12. `ScrollCatcher` לא מתעלם מ־`momentumPhase`.** הווליום ממשיך לזוז אחרי שהאצבע עוזבת. (`eb4251a`)
  `PlayerView.swift:632-637`.
  - **בוצע:** אירועי גלילה עם `momentumPhase` לא ריק לא משנים את הווליום. גלגלת עכבר לא שולחת momentum, ולכן היא
    לא מושפעת.
- [-] **L13. `tracks` משתמש ב־`current playlist` ולא בפלייליסט המבוקש.**
  `MusicBridge.swift:197`.
  - **דולג (נדיר, ומוגן כבר):** MiniDeck מציג רק את הרשימה של הפלייליסט שמתנגן, ו־`loadTracks` כבר זורק תשובה
    שה־ID שלה לא תואם (`r.playlistID == self.tracksFor`). שינוי הסקריפט ל־`first playlist whose persistent ID is`
    דורש בדיקה מול Music, למשל עם פלייליסטים חכמים או של Apple Music.
- [-] **L14. הפרסור תלוי בתווי בקרה (‎0x1D-0x1F) בתוך שמות.**
  `MusicBridge.swift:137`, `:209-216`.
  - **דולג (צריך בדיקה מול Music):** מעבר להחזרת AppleScript list ופרסור עם `NSAppleEventDescriptor` משנה את כל
    הסקריפטים ואת המבנה של התשובות. אי אפשר לאמת את זה בלי Music. נדיר: צריך תו בקרה בתוך שם של שיר. במקרה כזה
    `tracks` מחזיר רשימה ריקה, והוא לא קורס (נבדק ב־core-checks).
- [-] **L15. `ignoring application responses`: שגיאות של פקודות לא נרשמות.**
  `MusicBridge.swift:318-326`.
  - **דולג (החלטת תכנון):** fire-and-forget הוא בחירה מכוונת, כדי שהתור לא ייחסם מאחורי `play playlist` איטי.
    המחיר, שגיאה שלא נרשמת, מוכר. ה־poll הבא מתקן את ה־UI.

## מבנה וביצועים (refactor)

הסקירה עצמה הציגה את אלה כשיפורים ולא כבאגים. כולם דולגו לפי ההנחיה להעדיף תיקוני נכונות על refactor. הם נשארים
פתוחים להחלטה.

- [-] **R1. `PlayerView` צופה ב־`PlayerModel` כולו,** ו־`position` משתנה בכל poll.
  **דולג (refactor):** הסקירה עצמה כתבה שהמצב "נסבל" (rebuild כל 5 שניות). ההוצאה ל־`Observed` נפרד נוגעת בכל
  ה־views, ואפשר לאמת אותה רק בהרצה.
- [-] **R2. `PlayerModel` גדול מדי.** לפצל ממנו `ArtworkLoader` ו־`ResumeController`.
  **דולג (refactor):** לא משנה התנהגות, וקשור לבדיקות עם fake bridge (המשך של M5).
- [-] **R3. `async` כפול** ב־`onLayoutChange` (`main.swift:65`) וב־`switchMode` (`main.swift:125`).
  **דולג (סיכון בלי הרצה):** החלפה ב־`frameDidChangeNotification` משפיעה על המיקום והגודל של החלון בשני המצבים.
  צריך לבדוק את זה על המסך.
- [-] **R4. `MarqueeView.configure()` בונה ומודד את הטקסט לפני בדיקת ה־key.**
  `Marquee.swift:126-136`.
  **דולג (ביצועים, סיכון בלי הרצה):** ה־key תלוי ברוחב הטקסט, כלומר במדידה עצמה, ולכן צריך cache של מדידה לפי
  content. שינוי שעלול לשבור את הגלילה, ואפשר לאמת אותו רק ויזואלית.
- [-] **R5. `tick()` קורא ל־`runningApplications` כל שנייה.** אפשר להחליף ב־notifications של NSWorkspace.
  `PlayerModel.swift:171`.
  **דולג (ביצועים):** הקריאה זולה. ה־polling הוא גם רשת ביטחון למקרה ש־notification מתפספס.
- [-] **R6. I/O סינכרוני על ה־main** (`ArtCache.image`, `TrackCache.load`, `PlaylistCache.load`).
  **דולג (refactor):** הקבצים קטנים, עד 600 px או JSON קצר. מעבר ל־async משנה את סדר ההצגה בהפעלה (השיר השמור
  מוצג מיד).
- [-] **R7. `fetchOnlineArtwork` עם `async`/`await` ו־`Task` שאפשר לבטל.**
  **דולג (refactor):** הסקירה מציינת שהקוד הנוכחי תקין. התיקונים הנחוצים (סטטוס HTTP ו־cache שלילי) נעשו ב־L3.
- [-] **R8. `NSImage` שאינו Sendable עובר בין `Cache.io` ל־main.**
  **דולג (refactor):** עובד בפועל, ו־strict concurrency לא מזהיר עליו. מעבר ל־`CGImage` או `Data` נוגע בכל
  ה־cache.
- [-] **R9. `nonisolated(unsafe)`: לקראת Swift 6 language mode.**
  **דולג (עתידי):** השימוש נכון היום, וכל מקום מתועד עם התור שלו. רלוונטי רק במעבר ל־Swift 6.
- [-] **R10. להעביר את לולאת הדילוג של `cue` ל־Swift,** כדי שאפשר יהיה לבטל אותה.
  **דולג (סיכון בלי הרצה):** הלולאה רגישה לתזמון של Music (דילוגים מהירים מדי נבלעים). צריך לבדוק את זה מול
  Music אמיתי.
- [-] **R11. `MusicBridge` כ־`actor` עם serial executor.**
  **דולג (refactor):** L7 ו־L8 סוגרים את הבעיות הקונקרטיות. מעבר ל־actor משנה את כל ממשק ה־bridge.
