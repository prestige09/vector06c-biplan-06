;==============================================================
;  БИПЛАН-06 - воздушный бой с боковым скроллингом
;  Вектор-06Ц, стандартная комплектация: 64К ОЗУ, ВИ53
;  Без квазидиска, дисковода и ПЗУ-вызовов. Загрузка с 0100h
;  Ассемблер: Pretty 8080 Assembler (svofski)
;
;  Плоскости экрана:
;   8000 - здания (1 бит)      A000,C000 - спрайты (XOR, 2 бита)
;   E000 - земля (1 бит)
;  Мир - кольцо 2048 точек. Координата X: 16 бит, 1/32 точки,
;  старший байт = столбец (8 точек). Y: старший байт = точки.
; ОГЛАВЛЕНИЕ
;   запуск, прерывание, звук и музыка, построение таблиц, экран и текст,
;   земля, здания, спрайты, снаряды, логика самолётов, управление,
;   вражеский лётчик, таран, уровни, зенитки, панель, меню, главный цикл,
;   тексты, графика, данные запуска, переменные
;
; КАРТА ПАМЯТИ
;   0038       JMP isr
;   0100-3DFF  код и данные (с initdat - нужны только при запуске)
;   3E00-5BFF  сдвинутые спрайты        5C00-63FF  узоры рельефа
;   6400-67FF  номера узоров            6800-6BFF  базы рельефа
;   6C00-6EFF  проекции скорости        6F00-74FF  сдвинутые здания
;   7500 BMAP  7600 снаряды  7700 адреса спрайтов  7800 пустой рельеф
;   7900-7CFF  переменные    7E00 стек прерывания  7FF0 основной стек
;   8000-FFFF  экран: младший байт адреса - строка (0 внизу),
;              старший - плоскость + столбец
;
; ПОРТЫ
;   00 режим ВВ55, 01 порт C (СС/УС/РУС), 02 бордюр и чтение клавиш,
;   03 прокрутка и выбор ряда, 08-0B таймер ВИ53, 0C палитра
;
; ЗАПИСЬ САМОЛЁТА (16 байт, рабочая копия cX...)
;   +0 X  +2 Y  +4 угол 0-15 (0 вправо, 4 вверх, 8 влево, 12 вниз)
;   +5 скорость  +6 газ 0-6  +7 состояние (0 нет, 1 земля, 2 полёт,
;   3 падает)  +8 переворот  +9 пауза огня  +10 пауза поворота
;   +11 район врага  +12 ожидание или скорость падения
;
; ВИДЫ ЗДАНИЙ: 0 свой ангар, 1 завод, 2 цистерна, 3 казарма,
;   4 зенитка, 5 корова, 6 развалины, 7 пустое место
;
; Развёрнутые повторы одинаковых строк ниже - намеренно, ради скорости.
;
;==============================================================
    .project biplan06.rom
    .org 100h

SPR     equ 3E00h       ; сдвинутые спрайты 20*4*96
PPAT    equ 5C00h       ; узоры края рельефа: 8 страниц (строк) * 256
PATNUM  equ 6400h       ; номер узора для столбца 4*256 (= TBASE xor 0C00h)
TBASE   equ 6800h       ; строка начала профиля 4*256
SCL     equ 6C00h       ; таблицы умножения 3*256
BLD     equ 6F00h       ; сдвинутые здания 8*4*48
BMAP    equ 7500h       ; столбец -> номер здания+1
PRJ     equ 7600h       ; снаряды 16*16
SPT     equ 7700h       ; адреса спрайтов
TZ      equ 7800h       ; пустой рельеф для первого кадра
VARS    equ 7900h
NB      equ 23
HOMEC   equ 20
GUARD   equ 48          ; высота панели внизу


; Точка входа (0100h). Порядок: стек, обнуление переменных, установка
; обработчика RST 7, чёрный экран, перенос исходной графики в экранную
; плоскость 8000, построение таблиц (~4 с), переход в меню.
start:
    di
    lxi sp,7FF0h
    xra a
    out 10h             ; квазидиск выключен, если он есть
    lxi h,VARS
clrv:               ; обнуление страниц 79-7E
    mvi m,0
    inx h
    mov a,h
    cpi 7Fh
    jnz clrv
    lxi h,0ACE1h
    shld seed           ; датчик случайных чисел
    mvi a,0C3h
    sta 38h
    lxi h,isr
    shld 39h
    mvi a,88h
    out 0               ; режим ВВ55
    call sndoff
    call black
    call fillhud
    lxi d,t_wait
    call putrec
    lxi h,initdat       ; данные запуска - в плоскость 8000
    lxi d,8000h
    lxi b,initend-initdat
cpi1:               ; перенос данных запуска
    mov a,m
    stax d
    inx h
    inx d
    dcx b
    mov a,b
    ora c
    jnz cpi1
    call waitpal
    lxi h,hallrom-initdat+8000h
    lxi d,hall
    mvi b,96
cpi2:               ; таблица рекордов в ОЗУ
    mov a,m
    stax d
    inx h
    inx d
    dcr b
    jnz cpi2
    call keydef         ; раскладка по умолчанию
    call bldspr
    call bldter
    call bldbld
    call bldscl
    jmp title

;--------------------------------------------------------------
; Прерывание 50 Гц. Допускает, что SP указывает на данные,
; читаемые через POP B: последняя пара восстанавливается из BC.
;--------------------------------------------------------------

; Вызывается 50 раз в секунду по кадровому импульсу.
; Задачи: счётчик кадров, опрос клавиатуры, звук мотора, эффекты, музыка.
; Особенность: спрайты читаются через SP (POP B), и RST 7 в этот момент
; затирает адресом возврата два байта ДАННЫХ. Они ещё лежат в BC, поэтому
; PUSH B возвращает их на место. Условие: пока SP указывает на данные,
; BC содержит последнюю прочитанную пару, а первое чтение идёт под DI.
; Сам обработчик работает на своём стеке 7E00h и выходит через JMP.
isr:
    shld ishl
    pop h
    shld isret+1
    push b
    pop b
    jc isr1
    lxi h,0
    dad sp
    jmp isr2
isr1:               ; DAD SP сбросит C - восстановим
    lxi h,0
    dad sp
    stc
isr2:               ; теперь флаги целы
    shld issp+1
    lxi sp,7E00h
    push psw
    push b
    push d
    lxi h,frm           ; счётчик кадров
    inr m
; --- клавиатура: вся матрица в kmat (1 = нажато)
    mvi a,8Ah
    out 0               ; режим ВВ55
    lxi h,kmat
    mvi a,0FEh \ out 3 \ in 2 \ cma \ mov m,a \ inr l
    mvi a,0FDh \ out 3 \ in 2 \ cma \ mov m,a \ inr l
    mvi a,0FBh \ out 3 \ in 2 \ cma \ mov m,a \ inr l
    mvi a,0F7h \ out 3 \ in 2 \ cma \ mov m,a \ inr l
    mvi a,0EFh \ out 3 \ in 2 \ cma \ mov m,a \ inr l
    mvi a,0DFh \ out 3 \ in 2 \ cma \ mov m,a \ inr l
    mvi a,0BFh \ out 3 \ in 2 \ cma \ mov m,a \ inr l
    mvi a,07Fh \ out 3 \ in 2 \ cma \ mov m,a \ inr l
    in 1                ; СС, УС, РУС/ЛАТ -> биты 0..2 девятого ряда
    cma
    rlc
    rlc
    rlc
    ani 7
    mov m,a
    mvi a,88h
    out 0               ; режим ВВ55
    mvi a,9
    out 2               ; бордюр, индекс цвета
    mvi a,0FFh
    out 3               ; ряд клавиш / прокрутка
; --- звук: мотор
    lda musoff          ; выключена игроком
    ora a
    jz snd0             ; играет музыка - канал 0 занят ею
    lda engon           ; тон мотора, 0 - тихо
    ora a
    jz snd0
    mov b,a
    lda frm             ; счётчик кадров
    ani 1
    jz snd1
    mvi a,7
snd1:               ; дрожание тона раз в кадр
    mov c,a
    mov a,b
    rrc
    rrc
    ani 3Fh
    mov b,a
    mvi a,58h
    sub b
    add c
    mov b,a
    mvi a,36h
    out 8               ; режим канала ВИ53
    xra a
    out 0Bh             ; делитель канала 0
    mov a,b
    out 0Bh             ; делитель канала 0
    mvi a,1
    sta engp            ; мотор звучал
    jmp snd2
snd0:               ; мотор молчит
    lda engp            ; мотор звучал
    ora a
    jz snd2
    xra a
    sta engp            ; мотор звучал
    mvi a,36h
    out 8               ; режим канала ВИ53
snd2:               ; эффекты и музыка
    lxi h,sfx1          ; эффект канала 1
    mvi b,76h
    call sfxch
    lxi h,sfx2          ; эффект канала 2
    mvi b,0B6h
    call sfxch
    call mustick
    pop d
    pop b
    pop psw
issp:               ; операнд подставлен в начале
    lxi sp,0
    lhld ishl
    ei
isret:              ; адрес подставлен в начале
    jmp 0

; канал эффекта: HL -> длительность, адрес(2); B = режим ВИ53

; Один кадр звукового эффекта.
; Вход: HL -> {остаток длительности, адрес элемента}, B = режим ВИ53
; (76h - канал 1, 0B6h - канал 2). Элемент: длительность в кадрах,
; делитель мл., ст.; ст.=0 - шум, мл. тогда маска высоты шума.
; Нулевая длительность завершает эффект.
sfxch:
    mov a,m
    ora a
    rz
    dcr a
    jnz sfxh
    mov d,h
    mov e,l
    inx h
    mov a,m
    inx h
    mov h,m
    mov l,a             ; HL = следующий элемент
    mov a,m
    ora a
    jnz sfxn
    stax d
    mov a,b
    out 8               ; тишина
    ret
sfxn:               ; следующий элемент
    stax d
    inx h
    push h
    inx h
    inx h
    mov a,l
    inx d
    stax d
    inx d
    mov a,h
    stax d
    pop h
    jmp sfxp
sfxh:               ; элемент ещё звучит
    mov m,a
    inx h
    mov a,m
    inx h
    mov h,m
    mov l,a
    dcx h
    dcx h
sfxp:                   ; HL -> мл, ст делителя; ст=0 - шум
    mov c,m
    inx h
    mov a,m
    ora a
    jnz sfxo
    push h
    call rnd
    pop h
    ana c
    adi 6
sfxo:               ; вывод делителя
    mov d,a
    mov a,b
    cpi 76h
    out 8               ; режим канала ВИ53
    mov a,c
    jnz sfxc2
    out 0Ah             ; делитель канала 1
    mov a,d
    out 0Ah             ; делитель канала 1
    ret
sfxc2:
    out 9               ; делитель канала 2
    mov a,d
    out 9               ; делитель канала 2
    ret

; запуск эффекта DE на канале 1 / 2

; Запустить эффект DE на канале 1 (мелодия) или, play2, на канале 2.
; На заставке эффекты отключены, чтобы не мешать музыке.
play1:
    lxi h,sfx1          ; эффект канала 1
    jmp play
play2:
    lxi h,sfx2          ; эффект канала 2
play:
    lda demo            ; на заставке звучит только музыка
    ora a
    rnz
    di
    mvi m,1
    inx h
    mov m,e
    inx h
    mov m,d
    ei
    ret

; Заглушить три канала: запись режима без счётчика останавливает выход.
sndoff:
    mvi a,36h
    out 8               ; режим канала ВИ53
    mvi a,76h
    out 8               ; режим канала ВИ53
    mvi a,0B6h
    out 8               ; режим канала ВИ53
    ret

;--------------------------------------------------------------
; Музыка: канал 0 - бас и ударные, 1 - мелодия, 2 - аккорды.
; Эффекты перебивают каналы 1 и 2, потом нота возвращается.
; Стиль меняется на границе доли: mwant -> mcur
;--------------------------------------------------------------

; Начать музыку. Вход: A = стиль (0 заставка, 1 тихо, 2 тревога,
; 3 бой, 4 бой с двумя врагами). Портит A, HL.
musstart:               ; A = стиль
    di
    sta mwant           ; нужный стиль
    mvi a,255
    sta mcur            ; текущий стиль
    sta mstep           ; шаг 0-15
    lxi h,0
    shld msong          ; начало мелодии
    shld lnote          ; и ldirt
    shld dkind          ; и dcnt
    xra a
    sta scnt            ; кадры аккорда
    sta bnote           ; нота баса
    inr a
    sta mcnt            ; кадров до шага
    sta muson           ; музыка идёт
    ei
    ret

; Остановить музыку и заглушить каналы.
musstop:
    di
    xra a
    sta muson           ; музыка идёт
    call sndoff
    ei
    ret


; Кадр музыки (из прерывания). Когда mcnt дошёл до нуля - новый шаг
; (1/16 такта): смена стиля на границе доли, смена такта, чтение мелодии,
; баса, ударных и аккордов. Затем вывод текущего кадра в каналы.
mustick:
    lda muson           ; музыка идёт
    ora a
    rz
    lda musoff          ; выключена игроком
    ora a
    rnz
    lxi h,mcnt          ; кадров до шага
    dcr m
    jnz mfrm
; --- новый шаг
    lda mstep           ; шаг 0-15
    inr a
    ani 15
    sta mstep           ; шаг 0-15
    ani 3
    jnz ms3
    lda mwant           ; нужный стиль
    lxi h,mcur          ; текущий стиль
    cmp m
    jz ms3
    mov m,a
    add a
    add a
    add a
    add a
    mov e,a
    mvi d,0
    lxi h,styles
    dad d
    lda msong           ; начало мелодии
    mov c,a
    lda msong+1         ; начало мелодии, ст. байт
    mov b,a             ; прежняя мелодия
    lxi d,mtempo        ; кадров на шаг
    mvi a,11
ms1:                ; копия описания стиля
    push psw
    mov a,m
    stax d
    inx h
    inx d
    pop psw
    dcr a
    jnz ms1
    lhld msong          ; начало мелодии
    mov a,l
    cmp c
    jnz ms2
    mov a,h
    cmp b
    jz ms3              ; та же тема - продолжаем с места
ms2:                ; другая мелодия - с начала
    shld mbar           ; следующий такт
    xra a
    sta mstep           ; шаг 0-15
    sta mbarn           ; номер такта
ms3:                ; начало такта?
    lda mstep           ; шаг 0-15
    ora a
    jnz ms6
    lhld mbar           ; следующий такт
    mov a,m
    inr a
    jnz ms4
    lhld msong          ; начало мелодии
ms4:                ; HL -> {мелодия, тоника, лад}
    mov a,m
    inx h
    mov e,m
    inx h
    mov d,m
    inx h
    shld mbar           ; следующий такт
    xchg
    shld mroot          ; тоника, лад
    mov l,a
    mvi h,0
    dad h
    dad h
    dad h
    dad h
    lxi d,leads
    dad d
    shld mlead          ; ноты такта
    lxi h,mbarn         ; номер такта
    inr m
    mov a,m
    ani 3
    lhld mdrum          ; ударные
    jnz ms5
    lhld mfill          ; сбивка
ms5:                ; каждый 4-й такт - сбивка
    shld mdr            ; ударные этого такта
ms6:                ; мелодия
    lda mstep           ; шаг 0-15
    mov e,a
    mvi d,0
    lhld mlead          ; ноты такта
    dad d
    mov a,m
    ora a
    jz ms8
    inr a
    jz ms7
    dcr a
ms7:
    sta lnote           ; 0 - пауза
    mvi a,1
    sta ldirt           ; обновить мелодию
    sta latt            ; кадр атаки
ms8:                ; бас
    lhld mbass          ; рисунок баса
    dad d
    mov a,m
    ora a
    jz ms9
    dcr a
    lxi h,mroot         ; тоника и лад
    add m
    sta bnote           ; нота баса
    mvi a,1
    sta bdirt           ; обновить бас
ms9:                ; ударные
    lhld mdr            ; ударные этого такта
    dad d
    mov a,m
    ora a
    jz ms10
    sta dkind           ; вид удара
    xra a
    sta dcnt            ; кадр удара
ms10:               ; аккорды
    lhld mstab          ; рисунок аккордов
    dad d
    mov a,m
    ora a
    jz ms11
    sta scnt            ; кадры аккорда
ms11:               ; перезарядка счётчика шага
    lda mtempo          ; кадров на шаг
    sta mcnt            ; кадров до шага
; --- вывод кадра: ударные и бас

; Вывод кадра. Ударные временно занимают канал баса: бочка - три
; падающих тона, малый - 4 кадра низкого шума, тарелка - 1 кадр высокого.
mfrm:
    lda dkind           ; вид удара
    ora a
    jz mbs
    mov b,a
    lxi h,dcnt          ; кадр удара
    mov a,m
    inr m
    mov c,a             ; кадр удара
    dcr b
    jz mkick
    dcr b
    jz msnare
    ora a               ; тарелка - 1 кадр
    jnz mdend
    call rnd
    mov c,a
    mvi b,1
    jmp mdout
mkick:              ; бочка
    cpi 3
    jnc mdend
    mvi b,0
    lxi h,kicks
    dad b
    mov b,m
    mvi c,0
    jmp mdout
msnare:             ; малый барабан
    cpi 4
    jnc mdend
    call rnd
    mov c,a
    ani 7
    adi 2
    mov b,a
mdout:
    call out0
    jmp mld
mdend:              ; удар кончился, вернуть бас
    xra a
    sta dkind           ; вид удара
    inr a
    sta bdirt           ; обновить бас
mbs:                ; бас
    lxi h,bdirt         ; обновить бас
    mov a,m
    ora a
    jz mld
    mvi m,0
    lda bnote           ; нота баса
    ora a
    jz mld
    call getnt
    call out0
; --- мелодия
mld:                ; мелодия
    lxi h,ldirt         ; обновить мелодию
    lda sfx1            ; эффект канала 1
    ora a
    jz ml1
    mvi m,1
    jmp mst
ml1:                ; эффект кончился?
    mov a,m
    ora a
    jz mst
    mvi m,0
    lda lnote           ; нота мелодии
    ora a
    jnz ml2
    mvi a,76h
    out 8               ; режим канала ВИ53
    jmp mst
ml2:                ; новая нота
    call getnt
    lxi h,latt          ; кадр атаки
    mov a,m
    ora a
    jz ml3
    mvi m,0             ; атака: кадр октавой выше
    mvi a,1
    sta ldirt           ; обновить мелодию
    mov a,b
    rar
    mov b,a
    mov a,c
    rar
    mov c,a
ml3:
    mvi a,76h
    out 8               ; режим канала ВИ53
    mov a,c
    out 0Ah             ; делитель канала 1
    mov a,b
    out 0Ah             ; делитель канала 1
; --- аккорд
mst:                ; аккорд: перебор 3 звуков по кадрам
    lxi h,scnt          ; кадры аккорда
    mov a,m
    ora a
    rz
    dcr m
    lda sfx2            ; эффект канала 2
    ora a
    rnz
    mov a,m
    ora a
    jnz mst1
    mvi a,0B6h
    out 8               ; режим канала ВИ53
    ret
mst1:
    mov e,a             ; 1..4
    lda mroot+1         ; тоника и лад, ст. байт
    ora a
    jz mst2
    mvi a,4
mst2:
    add e
    mov e,a
    mvi d,0
    lxi h,chords-1
    dad d
    lda mroot           ; тоника и лад
    add m
    call getnt
    mvi a,0B6h
    out 8               ; режим канала ВИ53
    mov a,c
    out 9               ; делитель канала 2
    mov a,b
    out 9               ; делитель канала 2
    ret

; BC -> делитель канала 0 (режим 3, меандр).
out0:                   ; BC -> канал 0
    mvi a,36h
    out 8               ; режим канала ВИ53
    mov a,c
    out 0Bh             ; делитель канала 0
    mov a,b
    out 0Bh             ; делитель канала 0
    ret

; Номер ноты A (1 = до контроктавы) -> делитель в BC. Портит HL.
getnt:                  ; A=нота -> BC=делитель
    add a
    mov l,a
    mvi h,0
    lxi b,notes
    dad b
    mov c,m
    inx h
    mov b,m
    ora a
    ret
kicks:  db 14h,28h,48h
chords: db 24,31,27,24, 24,31,28,24
; темп (кадров на шаг), мелодия, бас, ударные, сбивка, аккорды
styles:
    db 5
    dw m_title,b_title,d_title,d_titlef,s_title
    db 0,0,0,0,0
    db 8
    dw m_calm,b_calm,d_calm,d_calmf,s_calm
    db 0,0,0,0,0
    db 6
    dw m_calm,b_alert,d_alert,d_alertf,s_title
    db 0,0,0,0,0
    db 5
    dw m_war,b_war,d_war,d_warf,s_war
    db 0,0,0,0,0
    db 4
    dw m_war,b_war,d_war,d_warf,s_war

; настроение: 1 тихо, 2 враг недалеко, 3 враг рядом, 4 рядом двое

; Выбор стиля музыки по расстоянию до врагов. Рост напряжения сразу,
; спад - после 50 тактов (2 с), чтобы музыка не дёргалась.
mood:
    lxi b,0             ; B - рядом, C - недалеко
    mvi a,1
mo1:                ; цикл по врагам
    sta t1
    call getpl
    inx h
    mov d,m             ; столбец
    mov a,l
    adi 6
    mov l,a
    mov a,m
    cpi 2
    jnz mo4
    lda planes+1
    sub d
    jp mo2
    cma
    inr a
mo2:                ; расстояние в столбцах
    cpi 34
    jnc mo4
    mvi c,1
    cpi 16
    jnc mo4
    inr b
mo4:                ; следующий
    lda t1
    inr a
    cpi 5
    jnz mo1
    mov a,b
    ora a
    mov a,c
    jz mo5              ; 0/1
    mvi a,2
    dcr b
    jz mo5
    mvi a,3
mo5:
    inr a
    mov b,a
    lda mwant           ; нужный стиль
    cmp b
    jz mo6
    jc mo6
    lxi h,mhold         ; спад - только через 2 секунды
    dcr m
    rnz
mo6:                ; сменить стиль
    mov a,b
    sta mwant           ; нужный стиль
    mvi a,50
    sta mhold           ; выдержка стиля
    ret

; длит, делитель мл, ст (ст=0 - шум с маской мл)
S_SHOT: db 1,0,4,1,0,9,1,7,0,0
S_BOOM: db 4,0Fh,0,6,1Fh,0,8,3Fh,0,10,7Fh,0,0
S_HIT:  db 2,3,0,2,0,20h,2,3,0,0
S_BOMB: db 4,0,4,4,80h,4,4,0,5,4,80h,5,4,0,6,4,0,7,4,0,8,4,0,9,4,0,10,4,0,12,4,0,14,0
S_BRK:  db 1,0,3,1,80h,2,1,40h,3,0
S_LAND: db 3,0,12,3,0,10,6,0,8,0
S_WIN:  db 8,0E3h,0Bh,8,0F3h,8,8,0F2h,5,4,0E3h,0Bh,12,0F9h,5,8,0F3h,8,20,0F2h,5,0
S_LOSE: db 10,0F2h,0Bh,10,0E0h,0Eh,10,0E7h,11h,30,0E4h,17h,0


; Псевдослучайный байт: 16-битный сдвиговый регистр с обратной связью.
rnd:                    ; A = случайное, портит HL
    lhld seed           ; датчик случайных чисел
    dad h
    jnc rnd1
    mov a,l
    xri 2Dh
    mov l,a
rnd1:
    shld seed           ; датчик случайных чисел
    mov a,h
    xra l
    ret

;--------------------------------------------------------------
; Подготовка таблиц
;--------------------------------------------------------------

; Заранее сдвинуть каждый спрайт на 0,2,4,6 точек.
; Источник: 16 строк снизу вверх по 2 байта, сначала бит 1, потом бит 2 цвета.
; Результат: 3 столбца * (16 байт плоскости A000 + 16 байт C000) = 96 байт.
; Адреса готовых картинок складываются в SPT: (кадр*4+сдвиг)*2.
bldspr:                 ; 4 сдвига каждого спрайта по 2 точки
    lxi h,SPT
    shld pt             ; указатель таблицы
    lxi h,SPR
    shld pd             ; указатель приёмника
    lxi h,sprites-initdat+8000h
    shld ps             ; указатель источника
    mvi a,20
    sta n1              ; внешний счётчик
bs1:                ; цикл по спрайтам
    xra a
    sta n2              ; сдвиг / столбец
bs2:                ; цикл по сдвигам
    lhld pd             ; адрес в таблицу
    xchg
    lhld pt             ; указатель таблицы
    mov m,e
    inx h
    mov m,d
    inx h
    shld pt             ; указатель таблицы
    lhld ps             ; указатель источника
    xchg                ; DE = источник
    mvi c,0             ; плоскость*16+строка
bs3:                ; цикл по строкам
    push b
    ldax d
    mov b,a
    inx d
    ldax d
    mov c,a
    inx d
    push d
    call shl24          ; B,C,E
    pop h
    xthl                ; HL = счётчик (был BC), источник в стеке
    mov a,l
    push h
    push b
    push d
    lhld pd             ; указатель приёмника
    mov c,a
    mvi b,0
    dad b
    pop d
    pop b
    mov m,b
    push d
    lxi d,32
    dad d
    mov m,c
    dad d
    pop d
    mov m,e
    pop b
    pop d
    inr c
    mov a,c
    cpi 32
    jnz bs3
    lhld pd             ; указатель приёмника
    lxi b,96
    dad b
    shld pd             ; указатель приёмника
    lxi h,n2            ; сдвиг / столбец
    inr m
    mov a,m
    cpi 4
    jnz bs2
    xchg
    shld ps             ; указатель источника
    lxi h,n1            ; внешний счётчик
    dcr m
    jnz bs1
    ret

; сдвиг пары B,C вправо на n2*2 точек с выходом в E

; Сдвиг B:C вправо на n2*2 точек; вытесненные биты попадают в E.
shl24:
    mvi e,0
    lda n2              ; сдвиг / столбец
    add a
    rz
    mov d,a
sh1:                ; по одной точке
    ora a
    mov a,b
    rar
    mov b,a
    mov a,c
    rar
    mov c,a
    mov a,e
    rar
    mov e,a
    dcr d
    jnz sh1
    ret


; То же для зданий: 8 видов * 4 сдвига * 3 столбца * 16 строк, 1 бит.
bldbld:                 ; здания: 7 видов * 4 сдвига * (3*16)
    lxi h,BLD
    shld pd             ; указатель приёмника
    lxi h,bldgfx-initdat+8000h
    shld ps             ; указатель источника
    mvi a,8
    sta n1              ; внешний счётчик
bb1:                ; цикл по видам
    xra a
    sta n2              ; сдвиг / столбец
bb2:                ; цикл по сдвигам
    lhld ps             ; указатель источника
    xchg
    lhld pd             ; указатель приёмника
    mvi a,16
bb3:                ; цикл по строкам
    push psw
    ldax d
    mov b,a
    inx d
    ldax d
    mov c,a
    inx d
    push d
    push h
    call shl24
    pop h
    push h
    mov m,b
    mov a,e
    lxi d,16
    dad d
    mov m,c
    dad d
    mov m,a
    pop h
    inx h
    pop d
    pop psw
    dcr a
    jnz bb3
    lhld pd             ; указатель приёмника
    lxi b,48
    dad b
    shld pd             ; указатель приёмника
    lxi h,n2            ; сдвиг / столбец
    inr m
    mov a,m
    cpi 4
    jnz bb2
    xchg
    shld ps             ; указатель источника
    lxi h,n1            ; внешний счётчик
    dcr m
    jnz bb1
    ret

; рельеф: для каждого сдвига и столбца - база и 8 строк маски

; Построить таблицы рельефа из 256 опорных высот.
; Для каждого из 4 сдвигов камеры и 256 столбцов берутся 8 высот подряд;
; в TBASE идёт строка минимума, в PATNUM - номер узора из 8 байт над ней.
; Разных узоров всего около сотни, поэтому вместо 8 КБ хватает 3 КБ.
bldter:
    lxi h,TBASE
    shld pt             ; указатель таблицы
    xra a
    sta n2              ; сдвиг
bt1:                ; цикл по сдвигам
    xra a
    sta n1              ; столбец
bt2:                ; цикл по столбцам
    ; 16 высот подряд: столбцы c и c+1
    lda n1              ; внешний счётчик
    lxi d,hbuf
    call col8
    lda n1              ; внешний счётчик
    inr a
    call col8
    lda n2              ; сдвиг / столбец
    add a
    lxi h,hbuf
    mov e,a
    mvi d,0
    dad d
    shld ps             ; указатель источника
    mvi b,255           ; минимум
    mvi c,8
bt3:                ; поиск минимума
    mov a,m
    cmp b
    jnc bt4
    mov b,a
bt4:
    inx h
    dcr c
    jnz bt3
    lhld pt             ; указатель таблицы
    mov a,b
    adi GUARD
    mov m,a
    lxi d,pbuf
    mvi c,8             ; строки
bt5:                ; цикл по строкам узора
    push d
    lhld ps             ; указатель источника
    mvi d,8
    mvi e,0
bt6:                ; 8 точек строки
    mov a,b             ; высота > y ?
    cmp m
    mov a,e
    ral
    mov e,a
    inx h
    dcr d
    jnz bt6
    mov a,e
    pop d
    stax d
    inx d
    inr b
    dcr c
    jnz bt5
    call findpat        ; A = номер узора
    lhld pt             ; указатель таблицы
    mov b,a
    mov a,h
    xri 0Ch             ; TBASE -> PATNUM
    mov h,a
    mov m,b
    lhld pt             ; указатель таблицы
    inx h
    shld pt             ; указатель таблицы
    lxi h,n1            ; внешний счётчик
    inr m
    jnz bt2
    lxi h,n2            ; сдвиг / столбец
    inr m
    mov a,m
    cpi 4
    jnz bt1
    lxi h,TZ
bt7:                ; пустая таблица первого кадра
    mvi m,GUARD
    inr l
    jnz bt7
    ret

; найти узор pbuf среди готовых или добавить новый -> A=номер

; Найти узор pbuf в таблице PPAT или добавить. Выход: A = номер.
findpat:
    lda lastp           ; последний узор
    mov l,a
    call cmppat         ; соседний столбец чаще всего такой же
    mov a,l
    rz
    mvi l,0
fip1:               ; перебор готовых узоров
    lda npat            ; число узоров
    cmp l
    jz fip3
    lda pbuf+3
    mvi h,(PPAT>>8)+3
    cmp m
    jnz fip2
    call cmppat
    jz fip4
fip2:
    inr l
    jmp fip1
fip3:                   ; новый
    inr a
    sta npat            ; число узоров
    lxi d,pbuf
    mvi h,PPAT>>8
    mvi c,8
fip5:               ; запись нового
    ldax d
    mov m,a
    inx d
    inr h
    dcr c
    jnz fip5
fip4:               ; запомнить номер
    mov a,l
    sta lastp           ; последний узор
    ret
cmppat:                 ; узор L == pbuf ? (Z)
    lda npat            ; число узоров
    ora a
    jz cmpn
    lxi d,pbuf
    mvi h,PPAT>>8
    mvi c,8
cmp1:               ; сравнение 8 строк
    ldax d
    cmp m
    rnz
    inx d
    inr h
    dcr c
    jnz cmp1
    ret
cmpn:               ; таблица пуста
    inr a
    ret


; Восемь высот столбца A по адресу DE: целочисленная интерполяция
; между опорными точками (алгоритм Брезенхема, накопитель в L).
col8:                   ; A=столбец -> 8 высот по DE (интерполяция)
    mov l,a
    mvi h,0
    lxi b,hmap-initdat+8000h
    dad b
    mov b,m             ; h0
    inr a
    jnz co1
    lxi h,hmap-initdat+7FFFh
co1:
    inx h
    mov a,m
    sub b
    mov c,a             ; наклон на 8 точек
    mvi l,4
    mvi h,8
co2:                    ; L = накопитель (0..7), B = высота
    mov a,b
    stax d
    inx d
    mov a,l
    add c
    mov l,a
    jm co3
    cpi 8
    jc co4
    sui 8
    mov l,a
    inr b
    jmp co4
co3:                ; наклон вниз
    adi 8
    mov l,a
    dcr b
co4:                ; следующая точка
    dcr h
    jnz co2
    ret


; Таблицы v*0.375, v*0.6875, v*0.9375 - проекции скорости на оси
; для наклонов 67.5, 45 и 22.5 градуса. Умножение в игре не нужно.
bldscl:                 ; v*0.375, v*0.6875, v*0.9375
    lxi h,SCL
bc1:                ; v = 0..255
    mov a,l
    rrc
    rrc
    ani 3Fh
    mov b,a             ; v/4
    rrc
    ani 1Fh
    mov c,a             ; v/8
    add b
    mov m,a
    inr h
    mov a,l
    ora a
    rar
    add c
    mov d,a
    mov a,c
    rrc
    ani 0Fh
    mov e,a             ; v/16
    add d
    mov m,a
    inr h
    mov a,l
    sub e
    mov m,a
    dcr h
    dcr h
    inr l
    jnz bc1
    ret

;--------------------------------------------------------------
; Экран
;--------------------------------------------------------------

; Загрузить палитру. Цвета 0..3 в palet - ссылки на цвета времени
; суток из skies (выбирает уровень), 4 - чёрный, прочие - готовый байт
; BBGGGRRR. Запись идёт сразу после прерывания, пока луч вне экрана.
setpal:
    ei
    hlt
    lda palsel          ; 4 цвета времени суток: небо, земля, здание, детали
    add a
    add a
    mov e,a
    mvi d,0
    lxi h,skies
    dad d
    lxi d,pcol
    mvi b,4
sp0:                ; 4 цвета суток
    mov a,m
    stax d
    inx h
    inx d
    dcr b
    jnz sp0
    lxi h,palet+15
    mvi c,15
sp1:                ; цикл по индексам
    mov a,c
    out 2               ; бордюр, индекс цвета
    mov a,m
    cpi 5
    jnc sp2
    xchg                ; 0..3 - цвет из pcol, 4 - чёрный
    lxi h,pcol
    add l
    mov l,a
    mov a,m
    xchg
sp2:
    out 0Ch             ; цвет текущего индекса
    push h
    pop h
    out 0Ch             ; цвет текущего индекса
    dcx h
    dcr c
    jp sp1
    mvi a,9
    out 2               ; бордюр, индекс цвета
    ret

; Временная палитра запуска: видна только плоскость A000 (текст),
; данные в плоскости 8000 остаются чёрными.
waitpal:                ; виден только текст: бит2 белый
    ei
    hlt
    mvi c,15
wp1:                ; цикл по индексам
    mov a,c
    out 2               ; бордюр, индекс цвета
    ani 4
    jz wp2
    mvi a,0FFh
wp2:
    out 0Ch             ; цвет текущего индекса
    push h
    pop h
    out 0Ch             ; цвет текущего индекса
    dcr c
    jp wp1
    mvi a,9
    out 2               ; бордюр, индекс цвета
    ret

; Все 16 цветов чёрные: скрыть перерисовку экрана.
black:
    ei
    hlt
    mvi c,15
bl1:                ; цикл по индексам
    mov a,c
    out 2               ; бордюр, индекс цвета
    xra a
    out 0Ch             ; цвет текущего индекса
    push h
    pop h
    out 0Ch             ; цвет текущего индекса
    dcr c
    jp bl1
    ret
; индексы: бит3 здания, бит2/1 спрайты, бит0 земля
; здания+земля вместе = чёрный фон панели
palet:
    db 0,1,0Fh,0Fh,3Fh,3Fh,3,3
    db 2,4,0Fh,2Fh,3Fh,0FFh,3,72h
; день, утро, сумерки, ночь, пасмурно
skies:
    db 0EBh,21h,54h,49h
    db 0A7h,22h,0Bh,49h
    db 94h,19h,6Dh,0
    db 89h,10h,64h,0ADh
    db 0ADh,1Ah,53h,49h

; заполнить столбцы: H=плоскость, A=байт, C=начало, B=число строк (0=256)

; Залить полосу одной плоскости. H = старший байт плоскости,
; C = нижняя строка, B = число строк (0 = 256), A = байт.
fillpl:
    mvi d,32
fp1:                ; столбцы
    mov l,c
    mov e,b
fp2:                ; строки
    mov m,a
    inr l
    dcr e
    jnz fp2
    inr h
    dcr d
    jnz fp1
    ret


; Чёрный экран с текстом: плоскости 8000 и E000 = FF, спрайтовые = 0.
fillhud:                ; весь экран - чёрный фон (индекс 9)
    lxi b,0
    mvi h,0A0h
    xra a
    call fillpl
    mvi h,0C0h
    call fillpl
    mvi h,80h
    mvi a,0FFh
    call fillpl
    mvi h,0E0h
    jmp fillpl

; символ A в адрес HL (верхняя строка), DE сохраняется

; Символ A (код шрифта игры) по адресу HL - верхняя строка знакоместа.
; Выход: HL на следующее место. DE и BC сохраняются.
putc:
    push d
    push h
    mov l,a
    mvi h,0
    dad h
    dad h
    dad h
    lxi d,font
    dad d
    xchg
    pop h
    push h
    ldax d \ mov m,a \ inx d \ dcr l
    ldax d \ mov m,a \ inx d \ dcr l
    ldax d \ mov m,a \ inx d \ dcr l
    ldax d \ mov m,a \ inx d \ dcr l
    ldax d \ mov m,a \ inx d \ dcr l
    ldax d \ mov m,a \ inx d \ dcr l
    ldax d \ mov m,a \ inx d \ dcr l
    ldax d
    mov m,a
    pop h
    pop d
    inr h
    ret

; строка DE в HL, конец 0FFh

; Строка DE до байта 0FFh. HL - адрес на экране.
puts:
    ldax d
    cpi 0FFh
    rz
    call putc
    inx d
    jmp puts

; строка из записи: DE -> адрес(2), текст

; Запись {адрес экрана, строка 0FFh}; DE переходит к следующей записи.
putrec:
    ldax d
    mov l,a
    inx d
    ldax d
    mov h,a
    inx d
    call puts
    inx d
    ret

; крупная строка 16x21: HL - верх, DE - текст

; Крупная строка: каждый пиксель 2 по ширине, 3 по высоте.
putbig:
    ldax d
    cpi 0FFh
    rz
    push d
    push h
    mov l,a
    mvi h,0
    dad h
    dad h
    dad h
    lxi d,font
    dad d
    xchg
    pop h
    push h
    mvi c,7
pb1:                ; 7 строк буквы
    push b
    ldax d
    inx d
    push d
    mov c,a
    call dbl
    mov b,a             ; левая половина
    call dbl            ; A - правая
    mov m,b
    dcr l
    mov m,b
    dcr l
    mov m,b
    inr h
    mov m,a
    inr l
    mov m,a
    inr l
    mov m,a
    dcr h
    dcr l
    dcr l
    dcr l
    pop d
    pop b
    dcr c
    jnz pb1
    pop h
    pop d
    inr h
    inr h
    inx d
    jmp putbig

; Удвоить по ширине 4 старших бита C: 1010 -> 11001100. C сдвигается.
dbl:                    ; старшие 4 бита C -> 8 бит в A
    mvi e,4
    xra a
db1:
    mov d,a
    mov a,c
    ral
    mov c,a
    mov a,d
    jc db2
    ral
    ora a
    ral
    jmp db3
db2:
    ral
    stc
    ral
db3:
    dcr e
    jnz db1
    ret

; текст поверх поля XOR-ом (повтор стирает): HL, DE

; Строка DE поверх игрового поля в обе спрайтовые плоскости по XOR.
; Повторный вызов с теми же параметрами стирает её без следа.
msgx:
    ldax d
    cpi 0FFh
    rz
    push d
    push h
    mov l,a
    mvi h,0
    dad h
    dad h
    dad h
    lxi d,font
    dad d
    xchg
    pop h
    push h
    mvi c,8
mx1:                ; 8 строк
    ldax d
    mov b,a
    xra m
    mov m,a
    mov a,h
    xri 60h
    mov h,a
    mov a,m
    xra b
    mov m,a
    mov a,h
    xri 60h
    mov h,a
    inx d
    dcr l
    dcr c
    jnz mx1
    pop h
    pop d
    inr h
    inx d
    jmp msgx

;--------------------------------------------------------------
; Рельеф
;--------------------------------------------------------------
; camx -> экран. Для столбца сравниваются старая и новая база
; и номер узора; рисуется только то, что изменилось

; Перерисовать землю под камеру camx.
drawter:
    lhld camx           ; левый край экрана в мире
    mov c,h
    mov a,l
    rlc
    rlc
    ani 3
    adi TBASE>>8
    mov b,a             ; BC = новая таблица баз
    lhld told           ; таблица баз прошлого кадра
    xchg                ; DE = таблица прошлого кадра
    mov h,b
    mov l,c
    shld told           ; таблица баз прошлого кадра
    mvi h,0E0h          ; H = столбец экрана E000..FF00
dt1:                ; цикл по 32 столбцам
    ldax d
    mov l,a
    ldax b
    cmp l
    jz dtsame
    jc dt3
dt2:                    ; земля поднялась - долить
    mvi m,0FFh
    inr l
    cmp l
    jnz dt2
    jmp dt5
dt3:                    ; опустилась - стереть лишнее сверху
    adi 7
    sta t1
    mov a,l
    adi 7
    mov l,a
    lda t1
dt4:
    mvi m,0
    dcr l
    cmp l
    jnz dt4
dt5:
    mov a,b
    xri 0Ch
    mov b,a             ; -> PATNUM
    ldax b
    mov l,a
    jmp dt6
dtsame:                 ; база та же: а узор?
    mov a,b
    xri 0Ch
    mov b,a
    mov a,d
    xri 0Ch
    mov d,a
    ldax d
    mov l,a
    mov a,d
    xri 0Ch
    mov d,a
    ldax b
    cmp l
    mov l,a
    jnz dt6
    mov a,b
    xri 0Ch
    mov b,a
    jmp dtn             ; столбец не изменился
dt6:                    ; 8 строк узора L
    push d
    mov e,l
    mov a,b
    xri 0Ch
    mov b,a
    ldax b
    mov l,a
    mvi d,PPAT>>8
    ldax d \ mov m,a \ inr d \ inr l
    ldax d \ mov m,a \ inr d \ inr l
    ldax d \ mov m,a \ inr d \ inr l
    ldax d \ mov m,a \ inr d \ inr l
    ldax d \ mov m,a \ inr d \ inr l
    ldax d \ mov m,a \ inr d \ inr l
    ldax d \ mov m,a \ inr d \ inr l
    ldax d
    mov m,a
    pop d
dtn:                ; следующий столбец
    inr c
    inr e
    inr h
    jnz dt1
    ret

;--------------------------------------------------------------
; Здания (плоскость 8000)
;--------------------------------------------------------------

; Здания: для каждого стереть старое место (3 столбца) и тут же
; нарисовать новое. Делается сразу после прерывания, пока луч ещё вверху,
; поэтому мерцания внизу экрана не видно.
drawbld:
    lhld camx           ; смещение: bh1 - столбец, bs1 - сдвиг
    call camofs
    sta bshn            ; сдвиг зданий
    mov a,h
    sta bhn             ; новый столбец камеры
    lxi b,0             ; номер
db_1:               ; цикл по зданиям
    lxi h,tcol
    dad b
    mov e,m             ; столбец здания
    lda bho             ; старый столбец камеры
    mov d,a
    mov a,e
    sub d
    mov d,a             ; старое место
    adi 2
    cpi 34
    jnc db_2
    push b
    push d
    call bbase
    mov a,d
    mvi b,3
db_e:               ; стирание столбца
    cpi 32
    jnc db_e2
    push psw
    ori 80h
    mov h,a
    mov l,c
    xra a
    mov m,a \ inr l
    mov m,a \ inr l
    mov m,a \ inr l
    mov m,a \ inr l
    mov m,a \ inr l
    mov m,a \ inr l
    mov m,a \ inr l
    mov m,a \ inr l
    mov m,a \ inr l
    mov m,a \ inr l
    mov m,a \ inr l
    mov m,a \ inr l
    mov m,a \ inr l
    mov m,a \ inr l
    mov m,a \ inr l
    mov m,a
    pop psw
db_e2:
    inr a
    dcr b
    jnz db_e
    pop d
    pop b
db_2:               ; новое место
    lda bhn             ; новый столбец камеры
    mov d,a
    mov a,e
    sub d
    mov d,a
    adi 2
    cpi 34
    jnc db_9
    push b
    call bbase          ; C = нижняя строка
    push b
    mov a,d
    sta t1
    pop b
    pop h
    push h
    lxi d,ttype
    dad d
    mov a,m             ; вид
    add a
    add a
    mov e,a
    lda bshn            ; сдвиг зданий
    add e               ; вид*4+сдвиг
    mov l,a
    mvi h,0
    dad h
    dad h
    dad h
    dad h               ; *16
    mov d,h
    mov e,l
    dad h
    dad d               ; *48
    lxi d,BLD
    dad d
    xchg
    lda t1
    mvi b,3
db_4:               ; рисование столбца
    cpi 32
    jnc db_6
    sta t1
    ori 80h
    mov h,a
    mov l,c
    ldax d \ mov m,a \ inr l \ inx d
    ldax d \ mov m,a \ inr l \ inx d
    ldax d \ mov m,a \ inr l \ inx d
    ldax d \ mov m,a \ inr l \ inx d
    ldax d \ mov m,a \ inr l \ inx d
    ldax d \ mov m,a \ inr l \ inx d
    ldax d \ mov m,a \ inr l \ inx d
    ldax d \ mov m,a \ inr l \ inx d
    ldax d \ mov m,a \ inr l \ inx d
    ldax d \ mov m,a \ inr l \ inx d
    ldax d \ mov m,a \ inr l \ inx d
    ldax d \ mov m,a \ inr l \ inx d
    ldax d \ mov m,a \ inr l \ inx d
    ldax d \ mov m,a \ inr l \ inx d
    ldax d \ mov m,a \ inr l \ inx d
    ldax d
    mov m,a
    inx d
    lda t1
    jmp db_7
db_6:               ; за краем - пропустить данные
    lxi h,16
    dad d
    xchg
db_7:               ; следующий столбец
    inr a
    dcr b
    jnz db_4
    pop b
db_9:               ; следующее здание
    inr c
    mov a,c
    cpi NB
    jnz db_1
    lda bhn             ; новый столбец камеры
    sta bho             ; старый столбец камеры
    ret
; HL=камера -> H=столбец вычитания, A=сдвиг спрайта

; Разложить камеру на столбец (H) и сдвиг картинки (A = 0..3).
camofs:
    mov a,l
    rlc
    rlc
    ani 3
    rz
    inr h
    cma
    adi 5
    ani 3
    ret

; Строка земли под зданием в столбце E -> C.
bbase:                  ; E=столбец -> C = строка экрана
    mov l,e
    mvi h,TBASE>>8
    mov c,m
    ret

;--------------------------------------------------------------
; Спрайты 16x16, XOR, плоскости A000/C000
;--------------------------------------------------------------
; HL -> слот {адрес(2),столбец,строка,режим}; новое - в nA..nM
; режим: 0 нет, бит0 есть, бит1 вверх ногами, бит2 чужой цвет

; Обновить спрайт. HL -> слот со старым состоянием, новое в nA..nM.
; Если ничего не изменилось - выход; иначе стереть старый (XOR) и сразу
; нарисовать новый. XOR не портит другие спрайты и не требует буфера.
updspr:
    lxi d,nA            ; адрес картинки
    mvi b,5
us1:                ; сравнить 5 байт
    ldax d
    cmp m
    jnz us2
    inx h
    inx d
    dcr b
    jnz us1
    ret
us2:                    ; изменилось: стереть старое, рисовать новое
    mov a,b
    cma
    adi 6               ; 5-b
    mov e,a
    mov a,l
    sub e
    mov l,a
    push h
    lxi d,xA            ; адрес данных
    mvi b,5
us3:                ; старое состояние -> x..
    mov a,m
    stax d
    inx h
    inx d
    dcr b
    jnz us3
    lda xM              ; режим
    ora a
    cnz xorspr
    pop d
    lxi h,nA            ; адрес картинки
    mvi b,5
us4:                ; новое состояние -> слот
    mov a,m
    stax d
    inx h
    inx d
    dcr b
    jnz us4
    lhld nA             ; адрес картинки
    shld xA             ; адрес данных
    lhld nH             ; столбец
    shld xH             ; столбец
    lda nM              ; режим
    sta xM              ; режим
    ora a
    rz

; Наложить спрайт xA,xH,xL,xM на экран. Чужой самолёт рисуется теми
; же данными, но плоскости переставлены: жёлтый становится красным.
; Перевёрнутый самолёт - те же данные, строки сверху вниз.
; Столбцы вне 0..31 пропускаются - это отсечение по краям экрана.
xorspr:
    lxi h,0
    dad sp
    shld savsp          ; сохранённый SP
    lda xM              ; режим
    mvi b,0A0h
    ani 4
    jz xo1
    mvi b,0C0h
xo1:                ; первая плоскость
    mov a,b
    sta xB              ; плоскость
    mvi a,3
    sta xN              ; осталось столбцов
    lda xM              ; режим
    ani 2
    jnz xofl
xo2:                ; цикл по столбцам
    lda xH              ; столбец
    cpi 32
    jnc xo3
    mov h,a
    lda xB              ; плоскость
    add h
    mov h,a
    lda xL              ; строка
    mov l,a
    xchg
    lhld xA             ; адрес данных
    di
    sphl
    xchg
    pop b
    ei
    mov a,m \ xra c \ mov m,a \ inr l \ mov a,m \ xra b \ mov m,a \ inr l
    pop b \ mov a,m \ xra c \ mov m,a \ inr l \ mov a,m \ xra b \ mov m,a \ inr l
    pop b \ mov a,m \ xra c \ mov m,a \ inr l \ mov a,m \ xra b \ mov m,a \ inr l
    pop b \ mov a,m \ xra c \ mov m,a \ inr l \ mov a,m \ xra b \ mov m,a \ inr l
    pop b \ mov a,m \ xra c \ mov m,a \ inr l \ mov a,m \ xra b \ mov m,a \ inr l
    pop b \ mov a,m \ xra c \ mov m,a \ inr l \ mov a,m \ xra b \ mov m,a \ inr l
    pop b \ mov a,m \ xra c \ mov m,a \ inr l \ mov a,m \ xra b \ mov m,a \ inr l
    pop b \ mov a,m \ xra c \ mov m,a \ inr l \ mov a,m \ xra b \ mov m,a \ inr l
    mov a,l
    sui 16
    mov l,a
    mov a,h
    xri 60h
    mov h,a
    pop b \ mov a,m \ xra c \ mov m,a \ inr l \ mov a,m \ xra b \ mov m,a \ inr l
    pop b \ mov a,m \ xra c \ mov m,a \ inr l \ mov a,m \ xra b \ mov m,a \ inr l
    pop b \ mov a,m \ xra c \ mov m,a \ inr l \ mov a,m \ xra b \ mov m,a \ inr l
    pop b \ mov a,m \ xra c \ mov m,a \ inr l \ mov a,m \ xra b \ mov m,a \ inr l
    pop b \ mov a,m \ xra c \ mov m,a \ inr l \ mov a,m \ xra b \ mov m,a \ inr l
    pop b \ mov a,m \ xra c \ mov m,a \ inr l \ mov a,m \ xra b \ mov m,a \ inr l
    pop b \ mov a,m \ xra c \ mov m,a \ inr l \ mov a,m \ xra b \ mov m,a \ inr l
    pop b \ mov a,m \ xra c \ mov m,a \ inr l \ mov a,m \ xra b \ mov m,a \ inr l
    lhld savsp          ; сохранённый SP
    di
    sphl
    ei
xo3:                ; +32 к адресу данных
    lhld xA             ; адрес данных
    lxi b,32
    dad b
    shld xA             ; адрес данных
    lxi h,xH            ; столбец
    inr m
    lxi h,xN            ; осталось столбцов
    dcr m
    jnz xo2
    ret
xofl:                   ; то же, строки сверху вниз
    lda xH              ; столбец
    cpi 32
    jnc xo5
    mov h,a
    lda xB              ; плоскость
    add h
    mov h,a
    lda xL              ; строка
    mov l,a
    xchg
    lhld xA             ; адрес данных
    di
    sphl
    xchg
    pop b
    ei
    mov a,m \ xra c \ mov m,a \ dcr l \ mov a,m \ xra b \ mov m,a \ dcr l
    pop b \ mov a,m \ xra c \ mov m,a \ dcr l \ mov a,m \ xra b \ mov m,a \ dcr l
    pop b \ mov a,m \ xra c \ mov m,a \ dcr l \ mov a,m \ xra b \ mov m,a \ dcr l
    pop b \ mov a,m \ xra c \ mov m,a \ dcr l \ mov a,m \ xra b \ mov m,a \ dcr l
    pop b \ mov a,m \ xra c \ mov m,a \ dcr l \ mov a,m \ xra b \ mov m,a \ dcr l
    pop b \ mov a,m \ xra c \ mov m,a \ dcr l \ mov a,m \ xra b \ mov m,a \ dcr l
    pop b \ mov a,m \ xra c \ mov m,a \ dcr l \ mov a,m \ xra b \ mov m,a \ dcr l
    pop b \ mov a,m \ xra c \ mov m,a \ dcr l \ mov a,m \ xra b \ mov m,a \ dcr l
    mov a,l
    adi 16
    mov l,a
    mov a,h
    xri 60h
    mov h,a
    pop b \ mov a,m \ xra c \ mov m,a \ dcr l \ mov a,m \ xra b \ mov m,a \ dcr l
    pop b \ mov a,m \ xra c \ mov m,a \ dcr l \ mov a,m \ xra b \ mov m,a \ dcr l
    pop b \ mov a,m \ xra c \ mov m,a \ dcr l \ mov a,m \ xra b \ mov m,a \ dcr l
    pop b \ mov a,m \ xra c \ mov m,a \ dcr l \ mov a,m \ xra b \ mov m,a \ dcr l
    pop b \ mov a,m \ xra c \ mov m,a \ dcr l \ mov a,m \ xra b \ mov m,a \ dcr l
    pop b \ mov a,m \ xra c \ mov m,a \ dcr l \ mov a,m \ xra b \ mov m,a \ dcr l
    pop b \ mov a,m \ xra c \ mov m,a \ dcr l \ mov a,m \ xra b \ mov m,a \ dcr l
    pop b \ mov a,m \ xra c \ mov m,a \ dcr l \ mov a,m \ xra b \ mov m,a \ dcr l
    lhld savsp          ; сохранённый SP
    di
    sphl
    ei
xo5:                ; +32 к адресу данных
    lhld xA             ; адрес данных
    lxi b,32
    dad b
    shld xA             ; адрес данных
    lxi h,xH            ; столбец
    inr m
    lxi h,xN            ; осталось столбцов
    dcr m
    jnz xofl
    ret

; DE = X центра -> nH, A = сдвиг; NC - не виден

; Положение на экране. DE = X центра в мире. Выход: C=1 - виден,
; nH = левый столбец, A = сдвиг.
relx:
    lhld camx           ; левый край экрана в мире
    mov a,e
    ani 0C0h
    sub l
    mov e,a
    mov a,d
    sbb h
    dcr a               ; левый край = центр-8
    sta nH              ; столбец
    adi 2
    cpi 34
    rnc
    mov a,e
    rlc
    rlc
    ani 3
    stc
    ret
; A=кадр, B=сдвиг -> nA

; A = кадр, B = сдвиг -> адрес картинки в nA.
sprad:
    add a
    add a
    add b
    add a
    mov l,a
    mvi h,SPT>>8
    mov a,m
    inr l
    mov h,m
    mov l,a
    shld nA             ; адрес картинки
    ret


; Обновить 5 самолётов (слоты 0-4) и 4 взрыва (слоты 5-8).
drawpls:
    xra a
dp1:                ; цикл по самолётам
    sta pidx            ; номер самолёта
    call getpl          ; HL -> запись
    push h
    mov e,m
    inx h
    mov d,m
    inx h
    inx h
    mov a,m
    sta t1              ; Y
    inx h
    mov a,m
    sta t2              ; угол
    lxi b,3
    dad b
    mov a,m             ; состояние
    ora a
    jz dpno
    inx h
    mov a,m
    sta t3              ; переворот
    call relx
    jnc dpno
    mov b,a
    lda t3
    ora a
    lda t2
    jz dp2
    cma
    inr a
    ani 15
dp2:                ; кадр = угол или его зеркало
    call sprad
    lda t1
    adi GUARD-8
    mov c,a
    mvi b,1
    lda t3
    ora a
    jz dp3
    mov a,c
    adi 15
    mov c,a
    mvi b,3
dp3:                ; режим рисования
    mov a,c
    sta nL              ; строка
    lda pidx            ; номер самолёта
    ora a
    mov a,b
    jz dp4
    ori 4
dp4:                ; цвет
    sta nM              ; режим
    jmp dp5
dpno:               ; не виден
    call nospr
dp5:                ; обновить слот
    pop h
    lda pidx            ; номер самолёта
    call slotad
    call updspr
    lda pidx            ; номер самолёта
    inr a
    cpi 5
    jnz dp1
; взрывы
    xra a
dx1:                ; цикл по взрывам
    sta pidx            ; номер самолёта
    add a
    add a
    adi expl&255
    mov l,a
    mvi h,expl>>8
    mov a,m
    ora a
    jz dxno
    sta t2
    inx h
    mov e,m
    inx h
    mov d,m
    inx h
    mov a,m
    adi GUARD-8
    sta nL              ; строка
    call relx
    jnc dxno
    mov b,a
    lda t2
    rrc
    rrc
    ani 3
    mov c,a
    mvi a,19
    sub c
    call sprad
    mvi a,1
    sta nM              ; режим
    jmp dx2
dxno:
    call nospr
dx2:                ; обновить слот
    lda pidx            ; номер самолёта
    adi 5
    call slotad
    call updspr
    lda pidx            ; номер самолёта
    inr a
    cpi 4
    jnz dx1
    ret
nospr:
    lxi h,0
    shld nA             ; адрес картинки
    shld nH             ; столбец
    xra a
    sta nM              ; режим
    ret
slotad:                 ; A -> слот спрайта
    add a
    add a
    add a
    adi slots&255
    mov l,a
    mvi h,slots>>8
    ret
getpl:                  ; A -> запись самолёта
    add a
    add a
    add a
    add a
    adi planes&255
    mov l,a
    mvi h,planes>>8
    ret

;--------------------------------------------------------------
; Снаряды: +0 жизнь +1 тип(0 мой,1 чужой,2 бомба) +2 X +4 Y
;  +6 dX +8 dY +10 столбец,строка,вид на экране +13 нарисован
;--------------------------------------------------------------

; Все 16 снарядов: движение, столкновения, перерисовка.
doprj:
    lxi h,PRJ
pj1:                ; цикл по снарядам
    push h
    mov a,m
    ora a
    jz pj2
    call prjmove
pj2:
    pop h
    push h
    call prjdraw
    pop h
    mov a,l
    adi 16
    mov l,a
    jnz pj1
    ret


; Движение одного снаряда. HL -> запись (+0).
; Порядок проверок: верх мира, земля, здание, самолёты.
prjmove:
    dcr m
    inr l
    mov a,m
    sta ptyp            ; тип снаряда
    mov a,l
    adi 5               ; -> dX
    mov l,a
    mov c,m
    inr l
    mov b,m
    inr l
    mov e,m
    inr l
    mov d,m             ; BC=dX DE=dY
    lda ptyp            ; тип снаряда
    cpi 2
    jnz pm1
    xchg                ; тяготение
    push b
    lxi b,0FFD8h
    dad b
    pop b
    xchg
    mov m,d
    dcr l
    mov m,e
    inr l
pm1:                ; X += dX, Y += dY
    mov a,l
    sui 7               ; -> X
    mov l,a
    mov a,m
    add c
    mov m,a
    mov c,a
    inr l
    mov a,m
    adc b
    mov m,a
    mov b,a             ; BC = X
    inr l
    mov a,m
    add e
    mov m,a
    inr l
    mov a,m
    adc d
    mov m,a
    mov e,a             ; E = Y
    mov a,l
    sui 5
    mov l,a
    shld pcur           ; -> жизнь
    mov a,e
    cpi 206
    jnc pmdie           ; вылетел за верх
    adi GUARD
    mov d,a             ; строка
    mov a,c             ; земля
    rlc
    rlc
    ani 3
    adi TBASE>>8
    mov h,a
    mov l,b
    mov a,m
    mov l,a
    mov a,d
    cmp l
    jc pmgnd
    sub l
    cpi 14
    jnc pmair
    lda ptyp            ; у земли: здание?
    cpi 1
    jz pmair
    mov l,b
    mvi h,BMAP>>8
    mov a,m
    ora a
    jz pmair
    push b
    push d
    call killbld
    pop d
    pop b
    jmp pmboom
pmgnd:              ; удар о землю
    lda ptyp            ; тип снаряда
    cpi 2
    jnz pmdie
    push b              ; бомба рядом со зданием тоже поражает
    push d
    mov l,b
    mvi h,BMAP>>8
    mov a,m
    ora a
    jnz pmg1
    inr l
    mov a,m
    ora a
    jnz pmg1
    dcr l
    dcr l
    mov a,m
pmg1:               ; здание найдено?
    ora a
    cnz killbld
    pop d
    pop b
pmboom:             ; взрыв бомбы
    lda ptyp            ; тип снаряда
    cpi 2
    jnz pmdie
    mov a,e
    adi 4
    mov e,a
    call boom
pmdie:              ; снаряд исчезает
    lhld pcur           ; запись снаряда
    mvi m,0
    ret
pmair:                  ; попадание в самолёты: BC=X E=Y
    lda ptyp            ; тип снаряда
    cpi 1
    jz pmpl
    mvi a,1
pma1:               ; перебор врагов
    sta t1
    call hittest
    jc pma2
    lda t1
    inr a
    cpi 5
    jnz pma1
    ret
pma2:                   ; сбит враг
    mov a,l
    adi 7
    mov l,a
    mvi m,3             ; падает
    inx h
    inx h
    inx h
    inx h
    inx h
    mvi m,0
    lxi d,0200h
    call addsc
    lxi d,S_HIT
    call play1
    jmp pmdie
pmpl:               ; чужая пуля против игрока
    xra a
    call hittest
    rnc
    lda phit            ; броня
    ora a
    jz pmdie
    dcr a
    sta phit            ; броня
    jnz pmp1
    lxi h,planes+7
    mvi m,3
pmp1:               ; звук попадания
    lxi d,S_HIT
    call play1
    jmp pmdie

; самолёт A против точки BC=X,E=Y: C - попал; HL -> запись

; Попал ли снаряд (X=BC, Y=E) в самолёт A? C=1 - да, HL -> запись.
; Зона: 8 точек по X и 7 по Y в каждую сторону.
hittest:
    call getpl
    push h
    mov a,l
    adi 7
    mov l,a
    mov a,m             ; только летящие и стоящие
    dcr a
    cpi 2
    pop h
    rnc
    push h
    mov a,c
    sub m
    inr l
    mov a,b
    sbb m               ; старший байт разности: 0 или -1
    inr a
    cpi 2
    jnc ht0
    inr l
    inr l
    mov a,e
    sub m
    adi 7
    cpi 15
    pop h
    ret
ht0:
    pop h
    ora a
    ret

; перерисовка снаряда HL

; Стереть снаряд на старом месте и нарисовать на новом.
prjdraw:
    mov a,m
    sta t1              ; жизнь
    inr l
    mov a,m
    sta ptyp            ; тип снаряда
    inr l
    mov e,m
    inr l
    mov d,m
    inr l
    inr l
    mov a,m
    sta t2              ; Y
    mov a,l
    adi 8
    mov l,a             ; -> +13
    mov a,m
    ora a
    jz pd1
    mvi m,0
    push h
    push d
    dcr l
    mov a,m
    dcr l
    mov e,m
    dcr l
    mov d,m
    call dot            ; стереть
    pop d
    pop h
pd1:
    lda t1
    ora a
    rz
    push h
    lhld camx           ; левый край экрана в мире
    mov a,e
    ani 0C0h
    sub l
    mov e,a
    mov a,d
    sbb h
    mov d,a
    cpi 32
    pop h
    rnc
    mvi m,1
    dcr l
    mov a,e
    rlc
    rlc
    ani 3
    mov b,a
    lda ptyp            ; тип снаряда
    ani 2
    add a
    ora b
    mov m,a             ; вид = сдвиг | бомба*4
    dcr l
    mov b,a
    lda t2
    adi GUARD
    mov m,a
    mov e,a
    dcr l
    mov m,d
    mov a,b
; XOR точки: A=вид D=столбец E=строка

; XOR маленькой фигуры: A = вид (0-3 пуля, 4-7 бомба; мл. биты - сдвиг),
; D = столбец, E = нижняя строка.
dot:
    ani 7
    mov l,a
    mvi h,0
    lxi b,dotm
    dad h
    dad b
    mov b,m
    inx h
    mov c,m
    cpi 4
    mvi a,2
    jc do1
    mvi a,5
do1:                ; высота фигуры
    sta t3
    call dcol
    mov a,c
    ora a
    rz
    mov b,a
    inr d
    mov a,d
    cpi 32
    rnc
dcol:
    mov a,d
    adi 0A0h
    mov h,a
    call do2
    mov a,d
    adi 0C0h
    mov h,a
do2:
    mov l,e
    lda t3
    push d
    mov d,a
do3:                ; XOR строки
    mov a,m
    xra b
    mov m,a
    inr l
    dcr d
    jnz do3
    pop d
    ret
dotm:
    db 0C0h,0,30h,0,0Ch,0,3,0
    db 0F0h,0,3Ch,0,0Fh,0,3,0C0h

; новый снаряд: ptyp, prx, pry, prdx, prdy, prlf

; Создать снаряд из prlf,ptyp,prx,pry,prdx,prdy в свободной ячейке.
; Нет свободной - выстрел пропадает.
newprj:
    lxi h,PRJ
np1:                ; поиск свободной ячейки
    mov a,m
    ora a
    jz np2
np3:
    mov a,l
    adi 16
    mov l,a
    jnz np1
    ret
np2:
    lxi d,prlf          ; жизнь снаряда
    mvi b,10
np4:                ; заполнение
    ldax d
    mov m,a
    inx d
    inr l
    dcr b
    jnz np4
    ret

; взрыв: BC=X E=Y

; Взрыв в точке X=BC, Y=E: занять слот на 15 тактов и дать звук.
boom:
    push b
    push d
    lxi h,expl
    mvi d,4
bo1:                ; поиск свободного слота
    mov a,m
    ora a
    jz bo2
    inx h
    inx h
    inx h
    inx h
    dcr d
    jnz bo1
    lxi h,expl
bo2:                ; запись взрыва
    mvi m,15
    inx h
    mov m,c
    inx h
    mov m,b
    inx h
    mov a,e
    cpi 8
    jnc bo3
    mvi a,8
bo3:
    cpi 190
    jc bo4
    mvi a,190
bo4:
    mov m,a
    lxi d,S_BOOM
    call play1
    pop d
    pop b
    ret

; уничтожить здание A=номер+1

; Уничтожить здание. Вход: A = номер+1 (как в BMAP).
; Развалины, взрыв, метка с карты, очки.
killbld:
    dcr a
    mov c,a
    mvi b,0
    lxi h,tcol
    dad b
    mov e,m             ; столбец
    lxi h,ttype
    dad b
    mov a,m
    mvi m,6             ; развалины
    push psw
    mvi d,BMAP>>8
    xra a
    stax d
    inr e
    stax d
    dcr e
    mvi a,1
    sta bdirty          ; здание изменилось
    push d
    call mapdot         ; убрать с карты
    pop d
    mov b,e
    inr b
    mvi c,0
    mov l,e
    mvi h,TBASE>>8
    mov a,m
    sui GUARD-8
    mov e,a
    call boom
    pop psw
    cpi 5
    jz kb1
    lxi h,tleft         ; осталось целей
    dcr m
    lxi d,0100h
    jmp addsc
kb1:                    ; корову жалко: минус 200
    lxi h,score+1       ; счёт BCD, ст. байт
    mov a,m
    sui 2
    jnc kb2
    dcx h
    mov a,m
    ora a
    jz kb3
    dcr m               ; счёт сотен тысяч не бывает, хватает 1 шага
    inx h
    mov a,m
    adi 98h
    mov m,a
    ret
kb3:
    inx h
    xra a
kb2:                ; BCD-вычитание сотен
    mov b,a             ; десятичная поправка вычитания
    ani 0Fh
    cpi 10
    mov a,b
    jc kb4
    sui 6
kb4:
    mov m,a
    ret


; Прибавить к счёту DE (BCD).
addsc:                  ; DE = очки BCD
    lxi h,score+2
    mov a,m
    add e
    daa
    mov m,a
    dcx h
    mov a,m
    adc d
    daa
    mov m,a
    dcx h
    mov a,m
    aci 0
    daa
    mov m,a
    ret

;--------------------------------------------------------------
; Логика самолётов. Рабочая копия записи - cX...
;--------------------------------------------------------------

; Такт всех самолётов: запись копируется в cX.., обрабатывается
; по состоянию и копируется обратно.
doplanes:
    xra a
pl1:                ; цикл по самолётам
    sta pidx            ; номер самолёта
    call getpl
    push h
    lxi d,cX            ; X самолёта
    call copy16
    lda cS              ; состояние
    ora a
    jz plwait
    cpi 3
    jz plfall
    lda pidx            ; номер самолёта
    ora a
    jnz pl2
    lda demo            ; идёт заставка
    ora a
    jnz pld
    call pilot
    jmp pl3
pld:
    call tpilot
    jmp pl3
pl2:
    call aipilot
pl3:
    lda cS              ; состояние
    cpi 1
    jz plgnd
    cpi 2
    jnz plend
    call fly
    jmp plend
plgnd:              ; на земле
    call ground
    jmp plend
plfall:             ; падает
    call fall
    jmp plend
plwait:             ; ждёт возрождения
    call respawn
plend:              ; сохранить запись
    pop h
    lxi d,cX            ; X самолёта
    xchg
    call copy16
    lda pidx            ; номер самолёта
    inr a
    cpi 5
    jnz pl1
    ret
copy16:                 ; HL -> DE
    mov a,m \ stax d \ inx h \ inx d
    mov a,m \ stax d \ inx h \ inx d
    mov a,m \ stax d \ inx h \ inx d
    mov a,m \ stax d \ inx h \ inx d
    mov a,m \ stax d \ inx h \ inx d
    mov a,m \ stax d \ inx h \ inx d
    mov a,m \ stax d \ inx h \ inx d
    mov a,m \ stax d \ inx h \ inx d
    mov a,m \ stax d \ inx h \ inx d
    mov a,m \ stax d \ inx h \ inx d
    mov a,m \ stax d \ inx h \ inx d
    mov a,m \ stax d \ inx h \ inx d
    mov a,m \ stax d \ inx h \ inx d
    mov a,m \ stax d \ inx h \ inx d
    mov a,m \ stax d \ inx h \ inx d
    mov a,m \ stax d \ inx h \ inx d
    ret

; матрица + раскладка -> keys; клавиша музыки - здесь же
; биты: 0 на себя,1 от себя,2 газ-,3 газ+,4 огонь,5 бомба,6 переворот,7 тормоз

; Собрать байт keys из матрицы kmat по назначенным клавишам.
readkeys:
    lxi d,kbr+8         ; ряды
    lxi b,kbm+8         ; маски
    call rkbit
    lxi h,mkold         ; клавиша музыки была нажата
    mov e,a
    cmp m
    mov m,a
    jz rk1
    ora a
    jz rk1
    di
    lda musoff          ; выключена игроком
    xri 1
    sta musoff          ; выключена игроком
    call sndoff
    mvi a,1
    sta ldirt           ; обновить мелодию
    sta bdirt           ; обновить бас
    ei
rk1:                ; остальные 8 действий
    lxi d,kbr+7
    lxi b,kbm+7
    mvi a,0
    sta keyt            ; собираемый байт
    mvi a,8
rk2:                ; от старшего бита к младшему
    push psw
    call rkbit
    adi 0FFh            ; нажато -> C=1
    lda keyt            ; собираемый байт
    ral
    sta keyt            ; собираемый байт
    dcx d
    dcx b
    pop psw
    dcr a
    jnz rk2
    lda keyt            ; собираемый байт
    sta keys            ; действия игрока
    ret
rkbit:              ; A = 0, если не нажата
    ldax d
    mov l,a
    mvi h,kmat>>8
    ldax b
    ana m
    ret
; раскладка по умолчанию и пересчёт кодов в ряд+маску

; Вернуть исходную раскладку. mkbind пересчитывает коды в ряд+маску.
keydef:
    lxi h,kdeft
    lxi d,kbind
    mvi b,9
kd1:                ; копия таблицы
    mov a,m
    stax d
    inx h
    inx d
    dcr b
    jnz kd1
mkbind:
    lxi h,kbind
    lxi d,kbr
    mvi b,9
mk1:                ; цикл по действиям
    mov a,m
    rrc
    rrc
    rrc
    ani 1Fh
    adi kmat&255
    stax d              ; младший байт адреса ряда
    mov a,m
    ani 7
    mov c,a
    mvi a,1
mk2:                ; маска = 1 << бит
    dcr c
    jm mk3
    add a
    jmp mk2
mk3:
    push h
    lxi h,9
    dad d
    mov m,a
    pop h
    inx h
    inx d
    dcr b
    jnz mk1
    ret
kdeft: db 5,7,4,6,63,64,0,52,45 ; ↑ ↓ ← → ПРОБЕЛ СС ТАБ Т М

; первая нажатая клавиша -> A (ряд*8+бит), 255 - нет

; Код любой нажатой клавиши: ряд*8+бит, 255 - ничего.
; Коды 64-66: СС, УС, РУС/ЛАТ.
scankey:
    lxi h,kmat
    mvi b,0
sk1:                ; цикл по рядам
    mov a,m
    ora a
    jnz sk2
    inx h
    mov a,b
    adi 8
    mov b,a
    cpi 72
    jnz sk1
    mvi a,255
    ret
sk2:                ; поиск бита
    rar
    jc sk3
    inr b
    jmp sk2
sk3:
    mov a,b
    ret
; дождаться отпускания и нового нажатия

; Дождаться отпускания, затем нового нажатия. A = код клавиши.
getk:
    hlt
    call scankey
    inr a
    jnz getk
gk1:
    hlt
    call scankey
    cpi 255
    jz gk1
    ret

; управление игрока

; Управление игрока: газ, расход топлива, переворот, пулемёт, бомбы,
; штурвал, взлёт.
pilot:
    lda keys            ; действия игрока
    mov b,a
    lda kold            ; действия прошлого такта
    xra b
    ana b
    sta kedge           ; только что нажатые
    mov a,b
    sta kold            ; действия прошлого такта
    ; газ
    lxi h,cGun          ; пауза огня
    mov a,m
    ora a
    jz pi1
    dcr m
pi1:                ; задержка автоповтора газа
    lxi h,thrt          ; автоповтор газа
    mov a,m
    ora a
    jz pi2
    dcr m
    jmp pi4
pi2:                ; газ
    lda cT              ; газ
    mov c,a
    mov a,b
    ani 0Ch
    jz pi4
    mvi m,4
    cpi 8
    jz pi3
    mov a,c
    ora a
    jz pi4
    dcr a
    sta cT              ; газ
    jmp pi4
pi3:                ; прибавить
    mov a,c
    cpi 6
    jnc pi4
    inr a
    sta cT              ; газ
pi4:                ; без топлива тяги нет
    lda fuel            ; топливо
    ora a
    jnz pi5
    sta cT              ; газ
pi5:                ; расход: чем больше газ, тем быстрее
    ; расход
    lxi h,ftick         ; доля расхода топлива
    lda cT              ; газ
    add m
    mov m,a
    cpi 72
    jc pi6
    sui 72
    mov m,a
    lda fuel            ; топливо
    ora a
    jz pi6
    dcr a
    sta fuel            ; топливо
pi6:                ; переворот
    ; переворот
    lda kedge           ; только что нажатые
    ani 40h
    jz pi7
    lda cS              ; состояние
    cpi 1
    jnz pif
    lda cV              ; на земле - разворот на месте
    ora a
    jnz pi7
    lda cA              ; угол
    xri 8
    sta cA              ; угол
pif:                ; сменить колёса/кабину
    lda cF              ; переворот
    xri 1
    sta cF              ; переворот
pi7:                ; пулемёт
    ; огонь
    lda keys            ; действия игрока
    ani 10h
    jz pi8
    lda cGun            ; пауза огня
    ora a
    jnz pi8
    lda ammo            ; патроны BCD
    ora a
    jz pi8
    adi 99h             ; BCD -1
    daa
    sta ammo            ; патроны BCD
    mvi a,4
    sta cGun            ; пауза огня
    xra a
    call shoot
    lxi d,S_SHOT
    call play1
pi8:                ; бомба
    ; бомба
    lda kedge           ; только что нажатые
    ani 20h
    jz pi9
    lda cS              ; состояние
    cpi 2
    jnz pi9
    lda bombs           ; бомбы
    ora a
    jz pi9
    dcr a
    sta bombs           ; бомбы
    lhld cX             ; X самолёта
    shld prx            ; X снаряда
    lhld cY             ; Y самолёта
    lxi d,0F600h
    dad d
    shld pry            ; Y снаряда
    lhld vdx            ; сдвиг по X за такт
    shld prdx           ; скорость по X
    lhld vdy            ; сдвиг по Y за такт
    shld prdy           ; скорость по Y
    lxi h,02FFh
    shld prlf           ; жизнь снаряда
    call newprj
    lxi d,S_BOMB
    call play2
pi9:                ; штурвал: шаг угла раз в 3 такта
    ; штурвал
    lxi h,cR            ; пауза поворота
    mov a,m
    ora a
    jz pi10
    dcr m
    ret
pi10:
    lda keys            ; действия игрока
    ani 3
    rz
    cpi 3
    rz
    mvi m,2
    mov b,a             ; 1 на себя, 2 от себя
    lda cS              ; состояние
    cpi 1
    jz pitake
    lda cF              ; переворот
    inr a
    xra b               ; b=1,F=0 -> 0 ; b=1,F=1 -> 3 ; b=2,F=0 -> 3; b=2,F=1 -> 0
    mvi c,1
    jz pi11
    mvi c,0FFh
pi11:               ; направление поворота
    lda cA              ; угол
    add c
    ani 15
    sta cA              ; угол
    ret
pitake:                 ; взлёт
    mov a,b
    cpi 1
    rnz
    lda cV              ; скорость
    cpi 40
    rc
    mvi a,2
    sta cS              ; состояние
    lxi h,cY+1          ; Y самолёта, ст. байт
    inr m
    inr m
    inr m
    lda cF              ; переворот
    ora a
    mvi a,1
    jz pita1
    mvi a,7
pita1:              ; угол набора
    sta cA              ; угол
    ret

; выстрел по курсу: A=тип

; Очередь по курсу самолёта cX... A = тип (0 мой, 1 чужой).
; Скорость пули = скорость самолёта + 170, не больше 255.
shoot:
    sta ptyp1           ; тип выстрела
    lda cV              ; скорость
    adi 170
    jnc sho1
    mvi a,255
sho1:
    sta tv              ; скорость для cosv
    lda cA              ; угол
    call cosv
    shld prdx           ; скорость по X
    mov b,h
    mov c,l
    lhld cX             ; X самолёта
    dad b
    shld prx            ; X снаряда
    lda cA              ; угол
    adi 12
    ani 15
    call cosv
    dad h
    dad h
    dad h
    shld prdy           ; скорость по Y
    mov b,h
    mov c,l
    lhld cY             ; Y самолёта
    dad b
    shld pry            ; Y снаряда
    lda ptyp1           ; тип выстрела
    mov h,a
    mvi l,13
    shld prlf           ; жизнь снаряда
    jmp newprj

; HL = tv * cos(A), со знаком

; HL = tv * cos(угол A), со знаком. Синус: угол + 12 (то есть -4).
cosv:
    mov e,a
    mvi d,0
    lxi h,costab
    dad d
    mov a,m
    ani 7
    jz cos0
    mov b,m
    cpi 4
    lda tv              ; скорость для cosv
    jz cos1
    mov l,a
    mov a,b
    ani 7
    adi (SCL>>8)-1
    mov h,a
    mov a,m
cos1:
    mov l,a
    mvi h,0
    mov a,b
    ora a
    rp
    mov a,l
    cma
    mov l,a
    mvi h,0FFh
    inx h
    ret
cos0:
    lxi h,0
    ret
costab:
    db 4,3,2,1,0,81h,82h,83h,84h,83h,82h,81h,0,1,2,3
gadj:                   ; добавка скорости от наклона
    db 0,-14,-26,-36,-40,-36,-26,-14,0,14,26,36,40,36,26,14

; земля под центром самолёта: A = строка экрана

; Строка земли под центром самолёта -> A.
gndat:
    lhld cX             ; X самолёта
    lxi d,0FF80h
    dad d
    mov a,l
    rlc
    rlc
    ani 3
    adi TBASE>>8
    mov l,h
    mov h,a
    mov a,m
    ret

; полёт

; Такт полёта: скорость тянется к газ*20 с поправкой на наклон,
; сдвиг по X и Y, сваливание на скорости ниже 26, касание земли и зданий.
fly:
    lda cT              ; цель = газ*20
    mov b,a
    add a
    add a
    add b
    add a
    add a
    mov b,a
    lda pidx            ; номер самолёта
    ora a
    mov a,b
    jnz fl1
    lda cA              ; угол
    mov e,a
    mvi d,0
    lxi h,gadj
    dad d
    mov a,m
    add b
    jp fl1
    ; отрицательно: 0 (но 96+40=136 тоже "минус")
    mov a,b
    cpi 64
    mov a,m
    jc fl0
    add b
    jmp fl1
fl0:
    xra a
fl1:                ; B = целевая скорость
    mov b,a
    lxi h,cV            ; скорость
    mov a,m
    cmp b
    jz fl3
    jc fl2
    dcr m
    jmp fl3
fl2:                ; разгон
    inr m
fl3:                ; проекции скорости
    mov a,m
    sta tv              ; скорость для cosv
    lda cA              ; угол
    call cosv
    shld vdx            ; сдвиг по X за такт
    xchg
    lhld cX             ; X самолёта
    dad d
    shld cX             ; X самолёта
    lda cA              ; угол
    adi 12
    ani 15
    call cosv
    dad h
    dad h
    dad h
    shld vdy            ; сдвиг по Y за такт
    lda pidx            ; номер самолёта
    ora a
    jnz fl6
    lda cV              ; сваливание
    cpi 26
    jnc fl6
    lhld vdy            ; сдвиг по Y за такт
    lxi d,0FE80h
    dad d
    shld vdy            ; сдвиг по Y за такт
    lda frm             ; счётчик кадров
    ani 0Eh
    jnz fl6
    lda cA              ; угол
    mov b,a
    mvi a,12
    sub b
    ani 15
    jz fl6
    cpi 8
    mvi a,1
    jc fl5
    mvi a,0FFh
fl5:                ; опускать нос к земле
    add b
    ani 15
    sta cA              ; угол
fl6:                ; новая высота
    lhld vdy            ; сдвиг по Y за такт
    xchg
    lhld cY             ; Y самолёта
    dad d
    mov a,h
    cpi 196
    jc fl7
    mvi h,195
fl7:                ; потолок мира
    shld cY             ; Y самолёта
    ; касание земли
    call gndat
    mov c,a             ; C = строка земли
    lda cY+1            ; Y самолёта, ст. байт
    adi GUARD
    sub c
    jc flhit
    cpi 7
    jc flhit
    cpi 20              ; задеть здание
    rnc
    lda pidx            ; номер самолёта
    ora a
    rnz
    lda cX+1            ; X самолёта, ст. байт
    mov l,a
    mvi h,BMAP>>8
    mov a,m
    ora a
    rz
    call killbld
    jmp crash

; Касание земли. Мягкая посадка: только игрок, скорость < 76,
; крен колёсами вниз, нос не дальше одного шага от горизонта,
; ровная площадка без зданий. Иначе - крушение.
flhit:
    lda pidx            ; номер самолёта
    ora a
    jnz crash
    lda cV              ; скорость
    cpi 76
    jnc crash
    lda cA              ; угол
    mov b,a
    lda cF              ; переворот
    ora a
    mov a,b
    jz fh1
    xri 8
fh1:                ; привести к полёту вправо
    inr a
    ani 15
    cpi 3
    jnc crash
    lda cX+1            ; ровно ли
    mov l,a
    mvi h,BMAP>>8
    mov a,m
    ora a
    jnz crash
    mvi h,TBASE>>8
    mov a,m
    inr l
    cmp m
    jnz crash
    dcr l
    dcr l
    cmp m
    jnz crash
    sui GUARD-7
    sta cY+1            ; Y самолёта, ст. байт
    lda cF              ; переворот
    add a
    add a
    add a
    sta cA              ; угол
    mvi a,1
    sta cS              ; состояние
    lxi d,S_LAND
    jmp play1

; разбег, пробег, обслуживание

; Разбег, пробег, тормоз и обслуживание на стоянке у ангара.
ground:
    lda cT              ; цель = газ*20
    mov b,a
    add a
    add a
    add b
    add a
    add a
    mov b,a
    lxi h,cV            ; скорость
    mov a,m
    cmp b
    jz gr2
    jnc gr1
    inr m
    jmp gr2
gr1:                    ; свободный пробег: -1 через такт
    lda hudalt          ; чёт/нечет такта
    ora a
    jz gr2
    dcr m
gr2:                ; тормоз
    lda keys            ; действия игрока
    ani 80h
    jz gr2b
    mov a,m             ; колёсный тормоз: -4 за такт
    ora a
    jz gr2b
    push psw
    push h
    lda sfx1            ; эффект канала 1
    ora a
    lxi d,S_BRK
    cz play1
    pop h
    pop psw
    sui 4
    jnc gr2a
    xra a
gr2a:
    mov m,a
gr2b:               ; движение по полосе
    mov a,m
    sta tv              ; скорость для cosv
    lda cA              ; угол
    call cosv
    shld vdx            ; сдвиг по X за такт
    xchg
    lhld cX             ; X самолёта
    dad d
    shld cX             ; X самолёта
    call gndat
    sui GUARD-7
    mov b,a
    lxi h,cY+1          ; Y самолёта, ст. байт
    mov a,m
    sub b
    mov m,b
    adi 1
    cpi 3
    jnc crash
    lda cX+1            ; X самолёта, ст. байт
    mov l,a
    mvi h,BMAP>>8
    mov a,m
    ora a
    jz gr3
    call killbld
    jmp crash
gr3:                ; стоим?
    lda cV              ; скорость
    ora a
    rnz
    lda cX+1            ; X самолёта, ст. байт
    sui HOMEC-7
    cpi 20
    jnc gr6
    ; дома: заправка, боезапас, ремонт
    lda fuel            ; топливо
    cpi 0FEh
    jnc gr4
    adi 2
    sta fuel            ; топливо
gr4:                ; патроны
    lda frm             ; счётчик кадров
    ani 6
    rnz
    lda ammo            ; патроны BCD
    cpi 99h
    jz gr5
    adi 1
    daa
    sta ammo            ; патроны BCD
gr5:                ; бомбы и броня
    lda frm             ; счётчик кадров
    ani 1Eh
    rnz
    mvi a,5
    sta bombs           ; бомбы
    mvi a,3
    sta phit            ; броня
    ret
gr6:                    ; встал вдали от дома без топлива
    lda fuel            ; топливо
    ora a
    rnz


; Гибель самолёта pidx: взрыв, состояние 0, пауза до возрождения.
crash:
    lhld cX             ; X самолёта
    mov b,h
    mov c,l
    lda cY+1            ; Y самолёта, ст. байт
    mov e,a
    call boom
    xra a
    sta cS              ; состояние
    mvi a,90
    sta cW              ; ожидание / скорость падения
    lda pidx            ; номер самолёта
    ora a
    jz crpl
    lda lpresp          ; пауза возрождения врага
    sta cW              ; ожидание / скорость падения
    ret
crpl:               ; минус самолёт
    lxi h,lives         ; запас самолётов
    dcr m
    ret


; Подбитый самолёт: штопор с растущей скоростью до земли.
fall:                   ; подбит: штопор до земли
    lda frm             ; счётчик кадров
    ani 6
    jnz fa1
    lxi h,cA            ; угол
    mov a,m
    inr a
    ani 15
    mov m,a
fa1:                ; скорость падения
    lda cA              ; угол
    ani 15
    mov c,a
    lxi h,cW            ; скорость падения растёт
    mov a,m
    cpi 80
    jnc fa2
    inr m
    inr m
fa2:                ; высота
    mov e,m
    mvi d,0
    lhld cY             ; Y самолёта
    xchg
    dad h
    dad h
    dad h
    mov a,e
    sub l
    mov l,a
    mov a,d
    sbb h
    mov h,a
    jc crash
    shld cY             ; Y самолёта
    lxi h,cV            ; скорость
    mov a,m
    ora a
    jz fa3
    dcr m
fa3:                ; снос по X
    mov a,m
    ora a
    rar
    mov e,a
    mvi d,0
    lda cF              ; переворот
    ora a
    jz fa4
    mov a,e
    cma
    mov e,a
    mvi d,0FFh
    inx d
fa4:                ; касание земли
    lhld cX             ; X самолёта
    dad d
    shld cX             ; X самолёта
    call gndat
    mov c,a
    lda cY+1            ; Y самолёта, ст. байт
    adi GUARD-6
    cmp c
    jc crash
    ret

; лётчик заставки: случайный курс в пределах экрана

; Лётчик белого самолёта на заставке: случайный курс в пределах
; экрана и случайные очереди.
tpilot:
    lxi h,cGun          ; пауза огня
    mov a,m
    ora a
    jz tp0
    dcr m
tp0:                ; случайная очередь
    call rnd
    mov b,a
    ani 7
    jnz tp1
    lda cGun            ; очередь
    ora a
    jnz tp1
    mvi a,5
    sta cGun            ; пауза огня
    push b
    xra a
    call shoot
    pop b
tp1:                ; иногда новый курс
    mov a,b
    ani 0F0h
    jnz tp2
    mov a,b
    ani 15
    sta tdir            ; курс заставки
tp2:                ; границы экрана
    lda cA              ; смотрим вправо? C=1
    adi 4
    ani 15
    cpi 8
    mvi b,3
    mvi c,13
    jc tp3
    mvi b,5
    mvi c,11
tp3:                ; слишком низко/высоко
    lda cY+1            ; Y самолёта, ст. байт
    cpi 126
    jc tp4
    mov b,c
    cpi 176
    jnc tp4
    lda cX+1            ; X самолёта, ст. байт
    mvi b,0
    ora a
    jm tp4
    cpi 7
    jc tp4
    mvi b,8
    cpi 25
    jnc tp4
    jmp tp5
tp4:                ; вынужденный курс
    mov a,b
    sta tdir            ; курс заставки
tp5:                ; общий с врагами поворот
    lda tdir            ; курс заставки
    sta want            ; желаемый курс
    mvi a,255
    sta aidist          ; расстояние до цели
    jmp ai15
; появление из-за края экрана

; Возрождение на заставке: вылет из-за края экрана.
trespawn:
    lxi h,cW            ; ожидание / скорость падения
    mov a,m
    ora a
    jz tr0
    dcr m
    rnz
tr0:                ; пора
    mvi a,1             ; обнулится ниже для игрока
    sta cF              ; переворот
    lda pidx            ; номер самолёта
    ora a
    jz tr1
    mov c,a
    lda nfoe            ; врагов на уровне
    cmp c
    rc
    mov a,c
    add a
    add a
    add a
    add a
    adi 118
    mov h,a
    mvi l,0
    shld cY             ; Y самолёта
    mov a,c             ; второй враг вылетает позже первого
    add a
    add a
    add a
    adi 1Ch
    mov h,a
    mvi l,0
    shld cX             ; X самолёта
    lxi h,5008h         ; угол 8, скорость 80
    shld cA             ; угол
    mvi a,4
    jmp tr2
tr1:                ; белый самолёт
    sta cF              ; переворот
    call plinit
    lxi h,9600h
    shld cY             ; Y самолёта
    lxi h,0FC00h
    shld cX             ; X самолёта
    lxi h,6400h
    shld cA             ; угол
    mvi a,5
tr2:                ; общие поля
    sta cT              ; газ
    mvi a,2
    sta cS              ; состояние
    mvi a,16
    sta cH              ; район врага
    xra a
    sta cGun            ; пауза огня
    sta cR              ; пауза поворота
    sta cW              ; ожидание / скорость падения
    ret


; Возрождение в игре: игрок - дома, враг - в своём районе,
; но не на глазах у игрока.
respawn:
    lda demo            ; идёт заставка
    ora a
    jnz trespawn
    lda pidx            ; номер самолёта
    ora a
    jnz rs1
    lxi h,cW            ; ожидание / скорость падения
    mov a,m
    ora a
    jz rs0
    dcr m
    rnz
rs0:                ; есть ли запас
    lda lives           ; запас самолётов
    ora a
    jz rsov
    jm rsov
    call plinit
    lxi h,plhome
    lxi d,cX            ; X самолёта
    jmp copy16
rsov:               ; игра окончена
    mvi a,1
    sta over            ; признак конца игры
    ret
rs1:                    ; враг: через ~20 с, если положен по уровню
    mov c,a
    lda nfoe            ; врагов на уровне
    cmp c
    rc
    lda frm             ; счётчик кадров
    ani 2
    rnz
    lxi h,cW            ; ожидание / скорость падения
    mov a,m
    ora a
    jz rs2
    dcr m
    rnz
rs2:                ; район и начальные данные
    mov a,c
    lxi h,foehome-1
    mov e,a
    mvi d,0
    dad d
    mov h,m
    mvi l,0
    lda planes+1        ; не появляться на глазах
    sub h
    adi 20
    cpi 40
    rc
    shld cX             ; X самолёта
    mov a,h
    sta cH              ; район врага
    lxi h,8C00h
    shld cY             ; Y самолёта
    lxi h,3808h
    shld cA             ; угол 8, скорость 56
    lda lpthr           ; газ врагов
    sta cT              ; газ
    mvi a,2
    sta cS              ; состояние
    mvi a,1
    sta cF              ; переворот
    xra a
    sta cGun            ; пауза огня
    sta cR              ; пауза поворота
    sta cW              ; ожидание / скорость падения
    ret
foehome: db 82,120,175,215
plhome:                 ; X,Y,угол,скор,газ,сост,перев,...
    dw 1080h,1B00h
    db 0,0,0,1,0,0,0,0,0,0,0,0


; Полный бак, 99 патронов, 5 бомб, 3 единицы брони.
plinit:                 ; полный боекомплект
    mvi a,0FFh
    sta fuel            ; топливо
    mvi a,99h
    sta ammo            ; патроны BCD
    mvi a,5
    sta bombs           ; бомбы
    mvi a,3
    sta phit            ; броня
    ret

;--------------------------------------------------------------
; Вражеский лётчик
;--------------------------------------------------------------

; Вражеский лётчик. Цель - игрок в радиусе lpagg, иначе свой район.
; Считает направление на цель (16 румбов), вблизи отворачивает,
; при угрозе земли тянет вверх, поворачивает на шаг раз в lpturn тактов
; и стреляет, когда цель точно по курсу.
aipilot:
    lxi h,cGun          ; пауза огня
    mov a,m
    ora a
    jz ai0
    dcr m
ai0:                ; выбор цели
    ; цель: игрок рядом и в воздухе, иначе свой район
    lda planes+7
    cpi 2
    jnz aihome
    lhld planes
    call aidx
    lda lpagg           ; |dX| < дальности обнаружения?
    mov e,a
    add e
    mov d,a
    mov a,h
    add e
    cmp d
    jnc aihome
    lda planes+3
    jmp ai1
aihome:             ; патрулирование
    lda cH              ; район врага
    mov h,a
    mvi l,0
    call aidx
    mvi a,130
ai1:                    ; HL = dX (1/32 точки), A = Y цели
    mov b,a
    dad h
    dad h               ; H = dX в 2-точках, со знаком
    mov a,h
    mvi c,0             ; C: бит0 влево, бит1 вниз
    ora a
    jp ai2
    cma
    inr a
    mvi c,1
ai2:                ; D = модуль dX
    mov d,a             ; D = |dx|
    lda cY+1            ; Y самолёта, ст. байт
    mov e,a
    mov a,b
    sub e
    jnc ai3
    cma
    inr a
    inr c
    inr c
ai3:                ; E = модуль dY/2
    ora a
    rar
    mov e,a             ; E = |dy|
    ; направление 0..4 в первой четверти
    add a
    add a
    jc ai4
    cmp d
    mvi b,0
    jc ai8              ; 4dy<dx
ai4:                ; сравнение отношений dY/dX
    mov a,e
    rar
    ani 7Fh
    add e
    mvi b,1
    cmp d
    jc ai8
    mov a,d
    ora a
    rar
    add d
    jc ai5
    mvi b,2
    cmp e
    jnc ai8
ai5:
    mov a,d
    add a
    jc ai6
    add a
    jc ai6
    mvi b,4
    cmp e
    jc ai8
ai6:
    mvi b,3
ai8:                ; перенос в нужную четверть
    mov a,c
    rrc
    mov a,b
    jnc ai9
    mvi a,8
    sub b
ai9:                ; низ - зеркально
    mov b,a
    mov a,c
    ani 2
    mov a,b
    jz ai10
    cma
    inr a
    ani 15
ai10:               ; желаемый курс
    sta want            ; желаемый курс
    lda lpram           ; до 10-го уровня враг отворачивает вблизи
    ora a
    jnz ai10a
    mov a,d
    cpi 22
    jnc ai10a
    mov a,e
    cpi 18
    jnc ai10a
    lda cA              ; угол
    adi 4
    ani 15
    sta want            ; желаемый курс
    mvi d,255           ; и не стреляет в упор
ai10a:              ; земля впереди
    mov a,d
    sta aidist          ; расстояние до цели
    ; земля впереди важнее
    lda cA              ; угол
    adi 4
    ani 15
    cpi 8               ; C=1 летим вправо
    lda cX+1            ; X самолёта, ст. байт
    jnc ai11
    adi 5
    jmp ai12
ai11:               ; летим влево
    sui 5
ai12:               ; высота впереди и под собой
    mov l,a
    mvi h,TBASE>>8
    mov b,m
    lda cX+1            ; X самолёта, ст. байт
    mov l,a
    mov a,m
    cmp b
    jc ai13
    mov b,a
ai13:                   ; B = выше из двух
    mov a,b
    adi 30
    mov b,a
    lda demo            ; на заставке держаться выше текста
    ora a
    jz ai13a
    mvi b,GUARD+122
ai13a:              ; запас до земли
    lda cY+1            ; Y самолёта, ст. байт
    adi GUARD
    cmp b
    jnc ai15
    lda cA              ; угол
    adi 4
    ani 15
    cpi 8
    mvi a,3
    jc ai14
    mvi a,5
ai14:
    sta want            ; желаемый курс
    mvi a,255
    sta aidist          ; расстояние до цели
ai15:               ; поворот к want
    ; поворот
    lda want            ; желаемый курс
    lxi h,cA            ; угол
    sub m
    ani 15
    jz aifire
    mov b,a
    cpi 2
    jc ai16
    cpi 15
ai16:
    cnc aifire1         ; почти на цели - тоже стрелять
    mov a,b
    lxi h,cR            ; пауза поворота
    mov c,m
    dcr c
    jp ai18
    cpi 8
    mvi a,1
    jc ai17
    mvi a,0FFh
ai17:               ; шаг угла
    lxi h,cA            ; угол
    add m
    ani 15
    mov m,a
    sui 5
    cpi 7
    mvi a,1
    jc ai19
    mvi a,0
ai19:               ; колёсами вниз
    sta cF              ; переворот
    lda lpturn          ; тактов на поворот врага
    mov c,a
ai18:               ; пауза до следующего поворота
    mov a,c
    sta cR              ; пауза поворота
    ret
aifire1:
    ret
aifire:             ; огонь
    lda aidist          ; расстояние до цели
    cpi 56              ; ближе 112 точек
    rnc
    lda planes+7
    cpi 2
    rnz
    lda cGun            ; пауза огня
    ora a
    rnz
    lda lpfire          ; пауза стрельбы врага
    sta cGun            ; пауза огня
    mvi a,1
    call shoot
    lxi d,S_SHOT
    jmp play1
aidx:                   ; HL = HL - cX
    xchg
    lhld cX             ; X самолёта
    mov a,e
    sub l
    mov l,a
    mov a,d
    sbb h
    mov h,a
    ret

; таран: оба самолёта взрываются на месте
; зона касания: 12 точек по X, 10 по Y

; Таран: зона 12 точек по X и 10 по Y, оба взрываются на месте.
collide:
    lda planes+7        ; игрок в воздухе или на полосе
    dcr a
    cpi 2
    rnc
    mvi a,1
cl1:                ; цикл по врагам
    sta t3
    call getpl
    mov c,m             ; X врага
    inx h
    mov b,m
    inx h
    inx h
    mov e,m             ; Y врага
    mov a,l
    adi 4
    mov l,a
    mov a,m
    cpi 2
    jnz cl2
    lhld planes         ; HL = X игрока - X врага + 12 точек
    mov a,l
    sub c
    mov l,a
    mov a,h
    sbb b
    mov h,a
    lxi b,384
    dad b
    mov a,h
    cpi 3               ; 0..767
    jnc cl2
    lda planes+3
    sub e
    adi 10
    cpi 21
    jnc cl2
    lda t3              ; взорвать врага, затем игрока
    call blowup
    lxi d,0200h
    call addsc
    xra a
blowup:                 ; A = номер самолёта
    sta pidx            ; номер самолёта
    call getpl
    push h
    lxi d,cX            ; X самолёта
    call copy16
    call crash
    pop d
    lxi h,cX            ; X самолёта
    jmp copy16
cl2:                ; следующий
    lda t3
    inr a
    cpi 5
    jnz cl1
    ret

; параметры текущего уровня -> lp...

; Скопировать строку таблицы levels в lp...
loadlev:
    lda level           ; уровень
    dcr a
    add a
    add a
    add a
    mov e,a
    mvi d,0
    lxi h,levels
    dad d
    lxi d,lp
    mvi b,8
ll1:                ; 8 байт параметров
    mov a,m
    stax d
    inx h
    inx d
    dcr b
    jnz ll1
    lda lpmisc          ; биты 0-3 палитра, бит7 - таран
    mov b,a
    ani 80h
    sta lpram           ; разрешён таран
    mov a,b
    ani 15
    sta palsel          ; время суток
    ret
; врагов, газ, тактов на поворот, пауза между выстрелами,
; пауза возрождения, вероятность зениток, дальность, палитра

; Сложность 16 уровней.
levels:
    db 1,3,5,24,250,0,20,0
    db 1,3,5,22,250,0,22,1
    db 2,3,4,20,230,70,23,4
    db 2,3,4,19,210,85,24,2
    db 2,4,4,18,200,100,25,3
    db 3,4,4,17,180,110,26,0
    db 3,4,3,16,170,120,27,1
    db 3,4,3,15,160,130,28,4
    db 3,4,3,14,150,140,29,2
    db 4,4,3,13,140,150,30,3
    db 4,5,3,12,130,165,31,80h
    db 4,5,3,11,120,180,32,81h
    db 4,5,2,10,110,195,34,84h
    db 4,5,2,9,100,210,36,82h
    db 4,5,2,8,90,230,38,80h
    db 4,6,2,7,80,250,40,83h

; двоичное A (0..99) -> B десятки, A единицы
dec2:
    mvi b,0
dc1:                ; вычитание десятков
    cpi 10
    rc
    sui 10
    inr b
    jmp dc1

; надпись "УРОВЕНЬ NN" XOR-ом; второй вызов стирает
levmsg:
    lda level           ; уровень
    call dec2
    inr a
    sta mbuf+1
    mov a,b
    inr a
    sta mbuf
    mvi a,0FFh
    sta mbuf+2
    lxi h,0ABB0h
    lxi d,t_lev
    call msgx
    lxi d,mbuf
    jmp msgx

; зенитки

; Зенитки: с вероятностью lpflak/256 выбрать случайное здание;
; если это зенитка и игрок рядом и выше неё - выстрел в его сторону.
flak:
    lda lpflak          ; вероятность попытки, 0 - молчат
    mov b,a
    call rnd
    cmp b
    rnc
    lda planes+7
    cpi 2
    rnz
    call rnd
    ani 1Fh
    cpi NB
    rnc
    mov c,a
    mvi b,0
    lxi h,ttype
    dad b
    mov a,m
    cpi 4
    rnz
    lxi h,tcol
    dad b
    mov d,m
    inr d
    mvi e,0             ; DE = X орудия
    mov l,d
    mvi h,TBASE>>8
    mov a,m
    sui GUARD-14
    mov b,a             ; Y
    lda planes+3
    sub b
    rc
    cpi 20
    rc
    mov c,a             ; dY
    lhld planes
    mov a,l
    sub e
    mov l,a
    mov a,h
    sbb d
    mov h,a
    adi 12
    cpi 24
    rnc
    push b
    mvi b,5
fk1:                ; dX / 32
    mov a,h
    ral
    mov a,h
    rar
    mov h,a
    mov a,l
    rar
    mov l,a
    dcr b
    jnz fk1
    shld prdx           ; скорость по X
    xchg
    shld prx            ; X снаряда
    pop b
    mov l,c
    mvi h,0
    dad h
    dad h
    dad h
    shld prdy           ; скорость по Y
    mov h,b
    mvi l,0
    shld pry            ; Y снаряда
    lxi h,0128h
    shld prlf           ; жизнь снаряда
    call newprj
    lxi d,S_SHOT
    jmp play1

;--------------------------------------------------------------
; Панель
;--------------------------------------------------------------

; Нарисовать неизменную часть панели: рельеф 1:8, подписи, метки целей.
hudinit:
    ; рельеф на карте 1:8
    lxi b,0             ; C = столбец мира = точка карты
hm1:                ; рельеф, 256 точек
    mvi b,TBASE>>8
    ldax b
    sui GUARD
    rrc
    rrc
    rrc
    ani 1Fh
    mov d,a             ; высота
    mov a,c
    call pixad          ; H=столбец, E=маска
    mvi l,18
    inr d
hm2:                ; столбик высоты
    mov a,h
    ori 0A0h
    mov h,a
    mov a,m
    ora e
    mov m,a
    mov a,h
    xri 60h
    mov h,a
    mov a,m
    ora e
    mov m,a
    mov a,h
    ani 1Fh
    mov h,a
    inr l
    dcr d
    jnz hm2
    inr c
    jnz hm1
    ; линия-граница
    mvi h,0A0h
    lxi b,012Fh
    mvi a,0FFh
    call fillpl
    mvi h,0C0h
    call fillpl
    lxi d,hudtxt
    mvi b,8
hm3:                ; подписи
    call putrec
    dcr b
    jnz hm3
    ; цели
    lxi b,0
hm4:                ; метки целей
    push b
    lxi h,ttype
    dad b
    mov a,m
    ora a
    jz hm5
    cpi 7
    jz hm5
    lxi h,tcol
    dad b
    mov e,m
    call mapdot
hm5:
    pop b
    inr c
    mov a,c
    cpi NB
    jnz hm4
    ret

; Точка A по горизонтали -> H = столбец, E = маска бита.
pixad:                  ; A=x -> H=столбец E=маска
    mov h,a
    ani 7
    mov l,a
    mov a,h
    rrc
    rrc
    rrc
    ani 1Fh
    mov h,a
    mvi e,80h
px1:                ; сдвиг маски
    dcr l
    rm
    mov a,e
    rrc
    mov e,a
    jmp px1

; Метка цели на карте, XOR (второй вызов убирает).
mapdot:                 ; E=столбец цели: метка 2 точки XOR
    mov l,e
    mvi h,TBASE>>8
    mov a,m
    sui GUARD
    rrc
    rrc
    rrc
    ani 1Fh
    adi 19
    mov d,a
    mov a,e
    push d
    call pixad
    mov b,e
    pop d
    mov a,h
    ori 0C0h
    mov h,a
    mov l,d
    call md1
    inr l
md1:
    mov a,m
    xra b
    mov m,a
    ret

; точки самолётов на карте

; Точки пяти самолётов на карте.
radar:
    xra a
ra1:                ; цикл по самолётам
    sta pidx            ; номер самолёта
    call getpl
    inx h
    mov d,m             ; x
    inx h
    inx h
    mov b,m             ; y
    inx h
    inx h
    inx h
    inx h
    mov c,m             ; состояние
    lda pidx            ; старая точка: адрес(2), маска
    add a
    add a
    adi mdots&255
    mov l,a
    mvi h,mdots>>8
    push h
    push b
    push d
    mov e,m
    inx h
    mov d,m
    inx h
    mov b,m
    mov a,b
    ora a
    jz ra2
    xchg
    call rdot
ra2:                ; новая точка
    pop d
    pop b
    mvi e,0
    mov a,c
    ora a
    jz ra3
    mov a,d
    call pixad
    mov a,b
    rrc
    rrc
    rrc
    ani 1Fh
    adi 20
    mov l,a
    lda pidx            ; номер самолёта
    ora a
    mvi a,0A0h
    jz ra4
    mvi a,0C0h
ra4:
    ora h
    mov h,a
    mov b,e
    push h
    call rdot
    pop d
ra5:                ; запомнить для стирания
    pop h
    mov m,e
    inx h
    mov m,d
    inx h
    mov m,b
    lda pidx            ; номер самолёта
    inr a
    cpi 5
    jnz ra1
    ret
ra3:                ; самолёта нет
    mvi b,0
    jmp ra5
rdot:                   ; HL адрес, B маска
    mov a,m
    xra b
    mov m,a
    inr l
    mov a,m
    xra b
    mov m,a
    ret

; за такт обновляется одно поле панели

; За вызов обновляется одно из восьми полей панели.
hud:
    lxi h,hudn          ; номер поля панели
    inr m
    mov a,m
    ani 7
    jz hd0
    dcr a
    jz hd1
    dcr a
    jz hd2
    dcr a
    jz hd3
    dcr a
    jz hd4
    dcr a
    jz hd5
    dcr a
    jz hd6
    lxi h,0BC07h        ; топливо
    lda fuel            ; топливо
    rrc
    rrc
    rrc
    ani 1Fh
    jmp bar
hd6:                ; газ
    lxi h,0BC10h        ; газ
    lda cT0             ; газ игрока для панели
    mov b,a
    add a
    add a
    add b
    adi 1               ; 0..31
bar:                    ; A=0..31
    mov c,a
    mvi b,4
br1:                ; 4 знакоместа шкалы
    mov a,c
    ora a
    mvi e,0
    jz br3
    mvi e,8
    cpi 8
    jnc br2
    mov e,a
br2:
    mov a,c
    sub e
    mov c,a
    mov a,e
br3:
    push h
    lxi h,barm
    mov e,a
    mvi d,0
    dad d
    mov a,m
    pop h
    push h
    dcr l \ mov m,a
    dcr l \ mov m,a
    dcr l \ mov m,a
    dcr l \ mov m,a
    dcr l \ mov m,a
    pop h
    inr h
    dcr b
    jnz br1
    ret
barm: db 0,80h,0C0h,0E0h,0F0h,0F8h,0FCh,0FEh,0FFh; маски заполнения
hd0:                ; счёт
    lxi h,0A510h
    lxi d,score         ; счёт BCD
prsc:               ; 3 байта BCD из DE
    mvi b,3
hd01:
    ldax d
    call puthex
    inx d
    dcr b
    jnz hd01
    ret
hd1:                ; самолёты
    lda lives           ; запас самолётов
    lxi h,0A407h
    jmp putdig
hd2:                ; броня
    lda phit            ; броня
    lxi h,0AA07h
    jmp putdig
hd3:                ; бомбы
    lda bombs           ; бомбы
    lxi h,0B007h
    jmp putdig
hd4:                ; патроны
    lda ammo            ; патроны BCD
    lxi h,0B607h
    jmp puthex
hd5:                ; уровень и цели
    lda level           ; уровень
    lxi h,0AE10h
    call putdec
    lda tleft           ; осталось целей
    lxi h,0B610h
putdec:                 ; A двоичное -> две цифры в HL
    call dec2
    mov c,a
    mov a,b
    call putdig
    mov a,c
    jmp putdig
puthex:             ; две цифры BCD
    push psw
    rrc
    rrc
    rrc
    rrc
    call putdig
    pop psw
putdig:             ; одна цифра
    ani 0Fh
    inr a
    jmp putc
hudtxt:                 ; жёлтые подписи (плоскость C000)
    dw 0C010h
    db 25,34,21,19,0FFh ; ОЧКИ
    dw 0CC10h
    db 30,27,0FFh ; УР
    dw 0D110h
    db 33,16,22,19,0FFh ; ЦЕЛИ
    dw 0D910h
    db 14,11,18,0FFh ; ГАЗ
    dw 0C007h
    db 28,11,23,0FFh ; САМ
    dw 0C607h
    db 12,27,24,0FFh ; БРН
    dw 0CC07h
    db 12,23,12,0FFh ; БМБ
    dw 0D207h
    db 26,11,29,0FFh ; ПАТ
    dw 0D907h
    db 29,25,26,0FFh ; ТОП

;--------------------------------------------------------------
; Экраны меню
;--------------------------------------------------------------
; вывести экран: DE -> записи {адрес, текст}, конец - слово 0

; Вывести список записей; конец - нулевой байт.
showscr:
    ldax d
    ora a
    rz
    call putrec
    jmp showscr
; чистый чёрный экран, DE = описание экрана

; Сменить экран меню: погасить, очистить, вывести DE, зажечь.
newscr:
    push d
    call black
    call fillhud
    pop d
    call showscr
    jmp setpal

; стрелка у пункта msel: XOR, второй вызов стирает. A сохраняется
mcursor:
    push psw
    lda msel            ; пункт меню
    mov b,a
    add a
    add a
    add a
    sub b
    add a               ; *14
    mov b,a
    mvi a,84h
    sub b
    mov l,a
    mvi h,0A7h
    lxi d,t_cur
    call msgx
    pop psw
    ret
t_cur:
    db 51,0FFh ; →

; --- инструкция: 4 страницы

; Четыре страницы инструкции. ПРОБЕЛ - дальше, АР2 - меню.
helpscr:
    xra a
hp1:                ; страница kn
    sta kn              ; номер строки
    add a
    mov e,a
    mvi d,0
    lxi h,helps
    dad d
    mov e,m
    inx h
    mov d,m
    call newscr
hp2:                ; ждать клавишу
    call getk
    cpi 10              ; АР2
    rz
    cpi 63
    jnz hp2
    lda kn              ; номер строки
    inr a
    cpi 4
    jnz hp1
    ret

; --- управление

; Экран управления: показать, переназначить, сбросить.
keyscr:
    lxi d,t_keys
    call newscr
    lxi h,kbind
    lxi d,kbnew
    mvi b,9
ks1:                ; копия раскладки
    mov a,m
    stax d
    inx h
    inx d
    dcr b
    jnz ks1
    call allkeys
ks2:                ; выбор
    call getk
    cpi 63
    rz
    cpi 10
    rz
    cpi 18
    jz ks3
    cpi 17
    jnz ks2
    call remap
    jmp keyscr
ks3:                ; сброс
    call keydef
    jmp keyscr
allkeys:                ; названия всех назначенных клавиш
    mvi c,0
ak1:
    push b
    mov a,c
    call keyname
    pop b
    inr c
    mov a,c
    cpi 9
    jnz ak1
    ret
keyad:                  ; A=действие -> HL = место названия
    mov b,a
    add a
    add b
    add a
    add a               ; *12
    mov b,a
    mvi a,0C8h
    sub b
    mov l,a
    mvi h,0C0h+22
    ret
keyname:
    mov c,a
    call keyad
    mvi b,0
    push h
    lxi h,kbnew
    dad b
    mov a,m
    pop h
; название клавиши с кодом A в HL

; Название клавиши с кодом A по адресу HL: один знак или имя.
putkey:
    push h
    mov c,a
    mvi b,0
    lxi h,kchr
    dad b
    mov a,m
    pop h
    cpi 200
    jc putc
    sui 200
    mov b,a
    lxi d,knames
pk1:
    mov a,b
    ora a
    jz puts
pk2:
    ldax d
    inx d
    inr a
    jnz pk2
    dcr b
    jmp pk1
keyclr:                 ; стереть поле названия, A=действие
    call keyad
    push h
    lxi d,t_blank
    call puts
    pop h
    ret
t_blank:
    db 0,0,0,0,0,0,0FFh ;       
; переназначение всех действий по очереди

; Опросить 9 действий подряд. Занятая клавиша не принимается;
; раскладка меняется, только если пройдены все девять.
remap:
    lxi d,t_ask
    call showscr
    mvi c,0
rm1:                ; очистить названия
    push b
    mov a,c
    call keyclr
    pop b
    inr c
    mov a,c
    cpi 9
    jnz rm1
    xra a
rm2:                ; цикл по действиям
    sta kn              ; номер строки
    call keyad
    lxi d,t_quest
    call puts
rm3:                ; ждать клавишу
    call getk
    cpi 10              ; АР2 - бросить, старая раскладка цела
    rz
    mov c,a
    lxi h,kbnew         ; клавиша уже занята?
    lda kn              ; номер строки
    mov b,a
    inr b
rm4:                ; поиск повтора
    dcr b
    jz rm5
    mov a,m
    inx h
    cmp c
    jnz rm4
    jmp rm3
rm5:                ; принять
    mov m,c
    lda kn              ; номер строки
    call keyclr
    lda kn              ; номер строки
    call keyname
    lda kn              ; номер строки
    inr a
    cpi 9
    jnz rm2
    lxi h,kbnew
    lxi d,kbind
    mvi b,9
rm6:                ; применить
    mov a,m
    stax d
    inx h
    inx d
    dcr b
    jnz rm6
    call mkbind
    mvi b,40
    jmp pause
t_quest:
    db 84,0FFh ; ?

; --- зал славы
hallscr:
    call drawhall
    lxi d,t_hall1
    call showscr
hs1:                ; ждать выхода
    call getk
    cpi 63
    rz
    cpi 10
    rz
    cpi 2
    rz
    jmp hs1

; Таблица из 8 мест.
drawhall:
    lxi d,t_hall
    call newscr
    xra a
dh1:                ; цикл по местам
    sta kn              ; номер строки
    call rowad          ; HL - экран, DE - запись
    push h
    lda kn              ; номер строки
    inr a
    mvi h,0A4h
    call putdig
    pop h
    push h
    mvi c,8
dh2:                ; имя
    ldax d
    inx d
    call putc
    dcr c
    jnz dh2
    pop h
    push h
    mov a,h
    adi 9
    mov h,a
    call prsc           ; DE -> очки, потом уровень
    pop h
    mvi h,0A0h+27
    ldax d
    call putdec
    lda kn              ; номер строки
    inr a
    cpi 8
    jnz dh1
    ret

; Место A -> HL = позиция имени на экране, DE = запись в таблице.
rowad:                  ; A=место -> HL = имя на экране, DE = запись
    mov b,a
    add a
    add b
    add a
    add a               ; *12
    mov e,a
    mvi d,0
    lxi h,hall
    dad d
    xchg
    add b
    add b
    add b
    add b               ; *16
    mov b,a
    mvi a,0B6h
    sub b
    mov l,a
    mvi h,0A8h
    ret
; счёт достоин таблицы? вставить и спросить имя

; Если счёт больше чьего-то - сдвинуть таблицу, вписать результат
; и дать набрать имя (до 8 знаков).
hallchk:
    lxi h,score         ; счёт BCD
    mov a,m
    inx h
    ora m
    inx h
    ora m
    rz
    xra a
hc1:                ; цикл по местам
    sta hrow            ; место в таблице
    call rowad
    lxi h,8
    dad d
    lxi d,score         ; счёт BCD
    mvi b,3
hc2:                ; сравнение 3 байт
    ldax d
    cmp m
    jc hc3              ; меньше - дальше
    jnz hc4
    inx h
    inx d
    dcr b
    jnz hc2
hc3:                ; следующее место
    lda hrow            ; место в таблице
    inr a
    cpi 8
    jnz hc1
    ret
hc4:                    ; сдвинуть нижние места
    lda hrow            ; место в таблице
    call rowad
    push d
    lxi h,hall+83       ; конец седьмой записи
    lxi d,hall+95
    lda hrow            ; место в таблице
    mov b,a
    mvi a,7
    sub b
    jz hc6
    mov b,a
    add a
    add b
    add a
    add a
    mov b,a             ; байт на сдвиг
hc5:                ; сдвиг вниз
    mov a,m
    stax d
    dcx h
    dcx d
    dcr b
    jnz hc5
hc6:                ; очистить имя
    pop h
    push h
    mvi b,8
hc7:
    mvi m,0
    inx h
    dcr b
    jnz hc7
    lda score           ; счёт BCD
    mov m,a
    inx h
    lda score+1         ; счёт BCD, ст. байт
    mov m,a
    inx h
    lda score+2
    mov m,a
    inx h
    lda level           ; уровень
    mov m,a
    xra a
    call musstart
    call drawhall
    lxi d,t_name1
    call showscr
    pop d               ; DE = имя
    lda hrow            ; место в таблице
    push d
    call rowad
    pop d
    xra a
    sta hpos            ; позиция в имени
hn1:                    ; HL экран, DE имя
    lda hpos            ; позиция в имени
    cpi 8
    jz hn2
    mvi a,52
    call putc
    dcr h
hn2:                ; ждать букву
    push h
    push d
    call getk
    pop d
    pop h
    cpi 2
    jz hn5
    cpi 3
    jz hn4
    mov c,a
    push h
    lxi h,kchr
    mvi b,0
    dad b
    mov b,m
    pop h
    cpi 63
    jnz hn3
    mvi b,0
hn3:                ; принять знак
    mov a,b
    cpi 200
    jnc hn2
    lda hpos            ; позиция в имени
    cpi 8
    jz hn2
    inr a
    sta hpos            ; позиция в имени
    mov a,b
    stax d
    inx d
    call putc
    jmp hn1
hn4:                    ; стереть последний знак
    lda hpos            ; позиция в имени
    ora a
    jz hn2
    dcr a
    sta hpos            ; позиция в имени
    cpi 7
    jz hn6
    xra a
    call putc
    dcr h
hn6:
    dcr h
    dcx d
    xra a
    stax d
    jmp hn1
hn5:                ; готово
    lda hpos            ; позиция в имени
    cpi 8
    rz
    xra a
    call putc
    ret

;--------------------------------------------------------------
; Заставка: главное меню на фоне воздушного боя
;--------------------------------------------------------------

; Главное меню. За текстом идёт настоящий бой тех же самолётов.
title:
    lxi sp,7FF0h
    xra a
    sta engon           ; тон мотора, 0 - тихо
    sta demo            ; идёт заставка
    lxi d,t_menu
    call black
    call fillhud
    lxi h,0A7F0h
    lxi d,t_name
    call putbig
    lxi h,0C7EFh        ; цветная кромка
    lxi d,t_name
    call putbig
    lxi d,t_menu
    call showscr
    lxi h,0AB44h        ; первая строка зала славы
    lxi d,hall
    mvi c,8
ti1:                ; имя рекордсмена
    ldax d
    inx d
    call putc
    dcr c
    jnz ti1
    lxi h,0B544h
    call prsc
    call mcursor
    ; показательный бой: жёлтый против двух красных
    call clrlev
    lxi h,0
    shld camx           ; левый край экрана в мире
    mvi a,1
    sta demo            ; идёт заставка
    mvi a,4             ; два врага
    sta level           ; уровень
    call loadlev
    call setpal
    lda muson           ; тема заставки не прерывается при возврате в меню
    ora a
    jz ti6
    lda mwant           ; нужный стиль
    ora a
    jz ti7
ti6:
    xra a
    call musstart
ti7:
    call scankey
    sta tkey            ; клавиша прошлого такта
    lda frm             ; счётчик кадров
    sta last            ; кадр начала такта
ti3:                ; цикл заставки
    lda last            ; кадр начала такта
    mov b,a
    lda frm             ; счётчик кадров
    sub b
    cpi 2
    jnc ti5
    hlt
    jmp ti3
ti5:                ; такт заставки
    lda frm             ; счётчик кадров
    sta last            ; кадр начала такта
    call drawpls
    call doprj
    call doplanes
    call collide
    call agex
    call readkeys
    call scankey
    lxi h,tkey          ; клавиша прошлого такта
    cmp m
    mov m,a
    jz ti3              ; ждём нового нажатия
    cpi 5
    jz tiup
    cpi 7
    jz tidn
    cpi 63
    jz tisel
    cpi 2
    jz tisel
    sui 17              ; цифры 1-4
    cpi 4
    jnc ti3
    call mcursor
    sta msel            ; пункт меню
    call mcursor
tisel:              ; выбран пункт
    xra a
    sta demo            ; идёт заставка
    lda msel            ; пункт меню
    ora a
    jz newgame
    lxi h,title         ; подэкраны возвращаются в меню
    push h
    dcr a
    jz keyscr
    dcr a
    jz hallscr
    jmp helpscr
tiup:               ; вверх
    mvi b,3
    jmp timv
tidn:               ; вниз
    mvi b,1
timv:               ; передвинуть стрелку
    push b
    call mcursor
    pop b
    lda msel            ; пункт меню
    add b
    ani 3
    sta msel            ; пункт меню
    call mcursor
    jmp ti3

;--------------------------------------------------------------
; Новая игра
;--------------------------------------------------------------

; Сброс счёта и запуск первого уровня.
newgame:
    lxi h,0
    shld score          ; счёт BCD
    xra a
    sta score+2
    sta over            ; признак конца игры
    mvi a,1
    sta level           ; уровень
    mvi a,3
    sta lives           ; запас самолётов
newlev:             ; вход на уровень
    call black
    call initlev
    call setpal
    mvi a,1
    call musstart
    mvi a,50
    sta mhold           ; выдержка стиля
    sta mtim            ; 2 секунды висит номер уровня
    call levmsg
    lda frm             ; счётчик кадров
    sta last            ; кадр начала такта

;--------------------------------------------------------------
; Главный цикл: 25 тактов в секунду
;--------------------------------------------------------------

; Главный цикл. Такт = 2 кадра (25 в секунду).
; Сначала земля и здания, потом спрайты, потом логика следующего такта.
main:
    lda last            ; кадр начала такта
    mov b,a
    lda frm             ; счётчик кадров
    sub b
    cpi 2
    jnc mn1
    hlt
    jmp main
mn1:                ; камера
    lda frm             ; счётчик кадров
    sta last            ; кадр начала такта
    lhld planes         ; камера: игрок в центре
    mov a,h
    sui 16
    mov h,a
    mov a,l
    ani 0C0h
    mov l,a
    xchg
    lhld camx           ; левый край экрана в мире
    mov a,h
    cmp d
    jnz mn2
    mov a,l
    cmp e
    jnz mn2
    lda bdirty          ; здание изменилось
    ora a
    jz mn3
mn2:                ; фон изменился
    xchg
    shld camx           ; левый край экрана в мире
    xra a
    sta bdirty          ; здание изменилось
    call drawter
    call drawbld
mn3:                ; спрайты и логика
    call drawpls
    call doprj
    call readkeys
    call doplanes
    lda planes+6
    sta cT0             ; газ игрока для панели
    call collide
    call flak
    lxi h,hudalt        ; карта и панель - через такт
    mov a,m
    xri 1
    mov m,a
    push psw
    cnz radar
    pop psw
    cz hud
    call agex
    call mood
    lda planes+7        ; мотор
    mov b,a
    dcr a
    cpi 2
    mvi a,0
    jnc mn6
    lda fuel            ; топливо
    ora a
    jz mn6
    lda planes+5
    ori 1
mn6:                ; тон мотора
    sta engon           ; тон мотора, 0 - тихо
    lxi h,mtim          ; показ номера уровня
    mov a,m
    ora a
    jz mn7
    dcr m
    cz levmsg           ; стереть надпись
mn7:                ; выход и конец игры
    lda kmat+1          ; АР2 - закончить игру
    ani 4
    jnz quit
    lda over            ; признак конца игры
    ora a
    jnz gameover
    lda tleft           ; осталось целей
    ora a
    jz levdone
    jmp main

agex:
    lxi h,expl          ; возраст взрывов
    mvi b,4
mn4:                ; взрывы стареют
    mov a,m
    ora a
    jz mn5
    dcr m
mn5:
    inx h
    inx h
    inx h
    inx h
    dcr b
    jnz mn4
    ret


; Все цели уничтожены: 40 тактов на догорание, премия, новый уровень.
levdone:                ; дать догореть
    lxi h,wtim          ; пауза конца уровня
    inr m
    mov a,m
    cpi 40
    jnz main
    xra a
    sta engon           ; тон мотора, 0 - тихо
    call musstop
    lxi d,S_WIN
    call play2
    lxi d,0500h
    call addsc
    lxi h,0A8B0h
    lxi d,t_win
    call msgx
    mvi b,150
    call pause
    lxi h,level         ; уровень
    mov a,m
    cpi 16
    jz victory
    inr m
    ani 3               ; после 4, 8, 12 уровня - ещё один самолёт
    jnz newlev
    lxi h,lives         ; запас самолётов
    inr m
    jmp newlev
victory:            ; пройдены все 16
    lxi d,5000h
    call addsc
    lxi d,S_WIN
    call play2
    lxi h,0A8B0h        ; убрать прошлую надпись
    lxi d,t_win
    call msgx
    lxi h,0A2B0h
    lxi d,t_vict
    call msgx
    mvi b,250
    call pause
    jmp quit

gameover:           ; самолёты кончились
    xra a
    sta engon           ; тон мотора, 0 - тихо
    call musstop
    lxi d,S_LOSE
    call play2
    lxi h,0ABB0h
    lxi d,t_over
    call msgx
    mvi b,150
    call pause
quit:               ; проверка зала славы
    lxi sp,7FF0h
    xra a
    sta engon           ; тон мотора, 0 - тихо
    call musstop
    call hallchk        ; попал в зал славы?
    jmp title
pause:
    hlt
    dcr b
    jnz pause
    ret


; Обнулить переменные уровня, снаряды и карту зданий.
clrlev:
    ; переменные уровня
    lxi h,ZLEV
il1:                ; переменные
    mvi m,0
    inx h
    mov a,h
    cpi (ZLEND>>8)+1
    jnz il1
    lxi h,PRJ
il2:                ; снаряды
    mvi m,0
    inr l
    jnz il2
    mvi h,BMAP>>8
il3:                ; карта зданий
    mvi m,0
    inr l
    jnz il3
    ret

; Подготовить уровень: параметры, цели, экран, панель, самолёты.
initlev:
    call clrlev
    call loadlev
    ; цели
    lxi h,trom
    lxi d,tcol
    mvi b,NB*2
il4:                ; копия таблицы целей
    mov a,m
    stax d
    inx h
    inx d
    dcr b
    jnz il4
    lxi b,0             ; состав целей зависит от уровня
il5:                ; цикл по целям
    lxi h,tminr
    dad b
    lda level           ; уровень
    sub m
    lxi h,ttype
    dad b               ; DAD портит C, поэтому проверяем знак
    ora a
    jp il5a
    mvi m,7             ; ещё не построено
    jmp il7
il5a:               ; уровень достигнут
    push h
    lxi h,tflr
    dad b
    mov a,m
    pop h
    ora a
    jz il5b
    mov e,a
    lda level           ; уровень
    cmp e
    jc il5b
    mvi m,4             ; усилено зениткой
il5b:               ; учесть цель
    mov a,m
    ora a
    jz il7
    cpi 5
    jz il6
    lda tleft           ; осталось целей
    inr a
    sta tleft           ; осталось целей
il6:                ; занять 2 столбца в BMAP
    lxi h,tcol
    dad b
    mov l,m
    mvi h,BMAP>>8
    mov a,c
    inr a
    mov m,a
    inr l
    mov m,a
il7:                ; следующая
    inr c
    mov a,c
    cpi NB
    jnz il5
    ; экран: небо сверху, панель снизу
    lxi b,0
    mvi h,0A0h
    xra a
    call fillpl
    mvi h,0C0h
    call fillpl
    lxi b,0D030h
    mvi h,80h
    call fillpl
    mvi h,0E0h
    call fillpl
    lxi b,3000h
    mvi a,0FFh
    mvi h,80h
    call fillpl
    mvi h,0E0h
    call fillpl
    call hudinit
    ; самолёты
    call plinit
    lxi h,plhome
    lxi d,planes
    call copy16
    lxi h,TZ
    shld told           ; таблица баз прошлого кадра
    mvi a,80h
    sta bho             ; старый столбец камеры
    lxi h,0FFFFh
    shld camx           ; левый край экрана в мире
    mvi a,8
    sta hudn            ; номер поля панели
il9:                    ; сразу вывести все поля
    call hud
    lda hudn            ; номер поля панели
    cpi 16
    jnz il9
    ret

t_wait:
    dw 0A984h
    db 26,25,15,14,25,29,25,13,21,11,45,45,45,0FFh ; ПОДГОТОВКА...
t_name:
    db 12,19,26,22,11,24,43,1,7,0FFh ; БИПЛАН-06
t_win:
    db 30,27,25,13,16,24,39,0,26,27,25,20,15,16,24,44,0FFh ; УРОВЕНЬ ПРОЙДЕН!
t_vict:
    db 13,28,16,0,2,7,0,30,27,25,13,24,16,20,44,0,26,25,12,16,15,11,44,0FFh ; ВСЕ 16 УРОВНЕЙ! ПОБЕДА!
t_lev:
    db 30,27,25,13,16,24,39,0,0FFh ; УРОВЕНЬ 
t_over:
    db 19,14,27,11,0,25,21,25,24,34,16,24,11,0FFh ; ИГРА ОКОНЧЕНА

font:
    db 0,0,0,0,0,0,0,0
    db 112,136,152,168,200,136,112,0
    db 32,96,32,32,32,32,112,0
    db 112,136,8,48,64,128,248,0
    db 248,16,32,16,8,136,112,0
    db 16,48,80,144,248,16,16,0
    db 248,128,240,8,8,136,112,0
    db 48,64,128,240,136,136,112,0
    db 248,8,16,32,64,64,64,0
    db 112,136,136,112,136,136,112,0
    db 112,136,136,120,8,16,96,0
    db 112,136,136,248,136,136,136,0
    db 248,128,128,240,136,136,240,0
    db 240,136,136,240,136,136,240,0
    db 248,128,128,128,128,128,128,0
    db 56,72,72,72,72,252,132,0
    db 248,128,128,240,128,128,248,0
    db 168,168,112,32,112,168,168,0
    db 112,136,8,48,8,136,112,0
    db 136,136,152,168,200,136,136,0
    db 168,136,152,168,200,136,136,0
    db 136,144,160,192,160,144,136,0
    db 56,72,72,72,72,72,136,0
    db 136,216,168,168,136,136,136,0
    db 136,136,136,248,136,136,136,0
    db 112,136,136,136,136,136,112,0
    db 248,136,136,136,136,136,136,0
    db 240,136,136,240,128,128,128,0
    db 112,136,128,128,128,136,112,0
    db 248,32,32,32,32,32,32,0
    db 136,136,136,120,8,8,112,0
    db 32,112,168,168,168,112,32,0
    db 136,136,80,32,80,136,136,0
    db 144,144,144,144,144,248,8,0
    db 136,136,136,120,8,8,8,0
    db 168,168,168,168,168,168,248,0
    db 168,168,168,168,168,252,4,0
    db 192,64,64,112,72,72,112,0
    db 136,136,136,200,168,168,200,0
    db 128,128,128,240,136,136,240,0
    db 112,136,8,56,8,136,112,0
    db 144,168,168,232,168,168,144,0
    db 120,136,136,120,40,72,136,0
    db 0,0,0,248,0,0,0,0
    db 32,32,32,32,32,0,32,0
    db 0,0,0,0,0,96,96,0
    db 0,96,96,0,96,96,0,0
    db 8,8,16,32,64,128,128,0
    db 32,112,168,32,32,32,32,0
    db 32,32,32,32,168,112,32,0
    db 0,32,64,248,64,32,0,0
    db 0,32,16,248,16,32,0,0
    db 254,254,254,254,254,254,254,0
    db 0,32,32,248,32,32,0,0
    db 0,0,0,0,96,32,64,0
    db 0,0,240,136,240,136,240,0
    db 0,0,248,32,32,32,32,0
    db 0,0,112,136,136,136,112,0
    db 0,0,240,136,136,240,128,0
    db 0,0,112,8,120,136,120,0
    db 0,0,112,136,248,128,112,0
    db 0,0,56,72,72,72,136,0
    db 0,0,144,160,192,160,144,0
    db 0,0,136,216,168,136,136,0
    db 0,0,136,136,200,168,200,0
    db 0,0,168,168,168,168,248,0
    db 0,0,136,136,248,136,136,0
    db 0,0,248,128,128,128,128,0
    db 0,0,56,72,72,252,132,0
    db 0,0,112,136,128,136,112,0
    db 96,32,32,32,32,32,112,0
    db 0,0,136,136,136,152,104,0
    db 8,8,120,136,136,136,120,0
    db 136,136,136,136,80,80,32,0
    db 32,0,96,32,32,32,112,0
    db 128,128,240,136,136,136,240,0
    db 0,0,240,136,136,136,136,0
    db 0,0,120,136,120,8,112,0
    db 64,160,160,64,168,144,104,0
    db 16,32,64,64,64,32,16,0
    db 64,32,16,16,16,32,64,0
    db 128,128,128,128,128,128,248,0
    db 248,128,128,240,128,128,128,0
    db 0,96,96,0,96,32,64,0
    db 112,136,8,16,32,0,32,0
trom: ; столбцы целей, затем виды
    db 12,42,50,57,70,78,85,97,108,116,122,134,143,150,158,171
    db 178,190,199,207,214,226,236
    db 0,5,3,2,4,1,2,3,4,1,2,5,3,4,1,2
    db 2,3,4,1,3,2,5
m_title: ; номер мелодии, тоника, 1=мажор
    db 0,15,0
    db 1,11,1
    db 2,13,1
    db 3,15,0
    db 4,8,0
    db 5,15,0
    db 6,10,1
    db 7,10,1
    db 8,18,1
    db 9,13,1
    db 10,8,0
    db 11,15,0
    db 12,11,1
    db 13,13,1
    db 14,15,0
    db 15,15,0
    db 255
m_calm: ; номер мелодии, тоника, 1=мажор
    db 16,8,1
    db 17,17,0
    db 18,13,1
    db 19,15,1
    db 20,8,1
    db 21,17,0
    db 22,10,0
    db 23,15,1
    db 24,13,1
    db 25,8,1
    db 26,10,0
    db 26,15,1
    db 255
m_war: ; номер мелодии, тоника, 1=мажор
    db 27,17,0
    db 28,17,0
    db 29,13,1
    db 30,15,1
    db 31,17,0
    db 32,8,1
    db 33,10,0
    db 34,12,1
    db 255
leads: ; ноты: 0 - держать, 255 - пауза, 1 = до контроктавы
    db 51,0,0,46,0,0,51,0,54,0,53,0,51,0,49,0
    db 51,0,0,47,0,0,42,0,0,0,44,0,46,0,47,0
    db 49,0,0,44,0,0,49,0,53,0,51,0,49,0,44,0
    db 46,0,0,0,0,0,42,0,46,0,255,0,46,46,49,0
    db 47,0,0,51,0,0,56,0,54,0,51,0,47,0,51,0
    db 46,0,0,51,0,0,54,0,53,0,51,0,46,0,51,0
    db 50,0,0,53,0,0,58,0,56,0,53,0,50,0,53,0
    db 46,0,0,0,53,0,50,0,46,0,255,0,46,0,50,0
    db 54,0,0,0,54,0,53,0,54,0,0,0,58,0,0,0
    db 56,0,0,0,53,0,0,0,49,0,51,0,53,0,0,0
    db 51,0,0,0,51,0,49,0,51,0,0,0,56,0,0,0
    db 54,0,0,0,51,0,0,0,46,0,0,0,255,0,0,0
    db 47,0,49,0,51,0,54,0,0,0,51,0,54,0,59,0
    db 56,0,53,0,49,0,53,0,0,0,56,0,61,0,56,0
    db 58,0,0,54,0,0,51,0,58,0,0,54,0,0,51,0
    db 51,0,0,0,0,0,0,0,255,0,0,0,46,0,49,0
    db 48,0,0,0,51,0,0,0,56,0,0,0,0,0,55,0
    db 53,0,0,0,48,0,0,0,0,0,0,0,255,0,0,0
    db 49,0,0,0,53,0,0,0,56,0,0,0,0,0,53,0
    db 51,0,0,0,0,0,0,0,46,0,0,0,255,0,0,0
    db 48,0,0,0,51,0,0,0,56,0,0,0,58,0,60,0
    db 56,0,0,0,53,0,0,0,0,0,0,0,255,0,0,0
    db 49,0,0,0,53,0,51,0,49,0,0,0,46,0,0,0
    db 51,0,0,0,0,0,0,0,255,0,0,0,51,0,0,0
    db 53,0,0,0,0,0,56,0,53,0,0,0,49,0,0,0
    db 51,0,0,0,0,0,48,0,0,0,0,0,255,0,0,0
    db 255,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0
    db 53,0,53,0,56,0,53,0,48,0,0,0,51,0,0,0
    db 53,0,53,0,56,0,58,0,60,0,58,0,56,0,55,0
    db 53,0,49,0,44,0,49,0,53,0,0,0,56,0,53,0
    db 55,0,51,0,46,0,51,0,55,0,0,0,58,0,55,0
    db 60,0,0,60,0,0,58,0,56,0,58,0,60,0,0,0
    db 63,0,0,60,0,0,56,0,51,0,56,0,60,0,56,0
    db 61,0,0,58,0,0,53,0,58,0,61,0,60,0,58,0
    db 60,0,55,0,52,0,48,0,52,0,55,0,58,0,60,0
b_title:
    db 1,0,13,0,1,0,13,1,0,1,13,0,1,0,8,13
b_calm:
    db 1,0,0,0,0,0,8,0,13,0,0,0,8,0,0,0
b_alert:
    db 1,0,1,0,13,0,1,0,1,0,1,0,13,0,8,0
b_war:
    db 1,1,13,1,1,1,13,1,1,1,13,1,8,8,13,8
d_title:
    db 1,0,3,0,2,0,3,1,1,0,3,0,2,0,3,3
d_titlef:
    db 1,0,3,0,2,0,3,1,1,0,2,0,2,2,2,2
d_calm:
    db 1,0,0,0,0,0,3,0,2,0,0,0,0,0,3,0
d_calmf:
    db 1,0,0,0,0,0,3,0,2,0,0,0,3,0,2,2
d_alert:
    db 1,0,3,0,2,0,3,0,1,0,1,0,2,0,3,0
d_alertf:
    db 1,0,3,0,2,0,3,0,1,0,1,0,2,0,2,2
d_war:
    db 1,0,3,1,2,0,3,0,1,0,1,3,2,0,3,2
d_warf:
    db 1,0,3,1,2,0,3,2,1,0,2,0,2,2,2,2
s_title:
    db 0,0,5,0,0,0,5,0,0,0,5,0,0,0,5,0
s_calm:
    db 0,0,0,0,5,0,0,0,0,0,0,0,5,0,0,0
s_war:
    db 5,0,0,5,0,0,5,0,0,0,5,0,5,0,0,0
notes: ; делители 1500000/f
    db 0,0,43,179,29,169,159,159,169,150,53,142,57,134,177,126
    db 149,119,222,112,137,106,142,100,233,94,150,89,142,84,207,79
    db 85,75,26,71,29,67,88,63,202,59,111,56,68,53,71,50
    db 117,47,203,44,71,42,232,39,170,37,141,35,142,33,172,31
    db 229,29,56,28,162,26,36,25,186,23,101,22,36,21,244,19
    db 213,18,199,17,199,16,214,15,243,14,28,14,81,13,146,12
    db 221,11,51,11,146,10,250,9,107,9,227,8,100,8,235,7
    db 121,7,14,7,169,6,73,6,239,5,153,5,73,5,253,4
tminr: ; уровень, с которого цель появляется
    db 1,1,1,2,1,5,8,1,3,10,1,1,7,1,11,4
    db 1,12,6,1,9,1,1
tflr: ; уровень, с которого цель превращается в зенитку (0 - никогда)
    db 0,0,0,10,0,0,0,4,0,14,0,0,0,0,8,0
    db 0,0,0,12,0,6,0
t_help1:
    dw 0C0F6h
    db 19,24,28,29,27,30,21,33,19,42,0,2,47,5,46,0,18,11,15,11,34,11,0FFh ; ИНСТРУКЦИЯ 1/4: ЗАДАЧА
    dw 0A0DEh
    db 30,24,19,34,29,25,17,39,0,13,28,16,0,24,11,18,16,23,24,38,16,0,33,16,22,19,45,0FFh ; УНИЧТОЖЬ ВСЕ НАЗЕМНЫЕ ЦЕЛИ.
    dw 0A0D2h
    db 19,32,0,23,16,29,21,19,0,13,19,15,24,38,0,24,11,0,21,11,27,29,16,0,13,24,19,18,30,45,0FFh ; ИХ МЕТКИ ВИДНЫ НА КАРТЕ ВНИЗУ.
    dw 0A0C6h
    db 23,19,27,0,18,11,23,21,24,30,29,0,13,0,21,25,22,39,33,25,46,0,22,16,29,19,0FFh ; МИР ЗАМКНУТ В КОЛЬЦО: ЛЕТИ
    dw 0A0BAh
    db 13,0,22,41,12,30,41,0,28,29,25,27,25,24,30,0,19,0,13,16,27,24,16,35,39,28,42,45,0FFh ; В ЛЮБУЮ СТОРОНУ И ВЕРНЕШЬСЯ.
    dw 0C0A2h
    db 26,11,24,16,22,39,0FFh ; ПАНЕЛЬ
    dw 0A096h
    db 30,27,0,0,43,0,30,27,25,13,16,24,39,54,0,13,28,16,14,25,0,19,32,0,2,7,0FFh ; УР  - УРОВЕНЬ, ВСЕГО ИХ 16
    dw 0A08Ah
    db 14,11,18,0,43,0,29,42,14,11,54,0,29,25,26,0,43,0,29,25,26,22,19,13,25,0FFh ; ГАЗ - ТЯГА, ТОП - ТОПЛИВО
    dw 0A07Eh
    db 28,11,23,0,43,0,18,11,26,11,28,0,28,11,23,25,22,16,29,25,13,0FFh ; САМ - ЗАПАС САМОЛЕТОВ
    dw 0A072h
    db 12,27,24,0,43,0,12,27,25,24,42,46,0,4,0,26,25,26,11,15,11,24,19,42,0FFh ; БРН - БРОНЯ: 3 ПОПАДАНИЯ
    dw 0A066h
    db 12,23,12,0,43,0,12,25,23,12,38,54,0,26,11,29,0,43,0,26,11,29,27,25,24,38,0FFh ; БМБ - БОМБЫ, ПАТ - ПАТРОНЫ
    dw 0C04Eh
    db 25,34,21,19,0FFh ; ОЧКИ
    dw 0A042h
    db 33,16,22,39,0,2,1,1,54,0,12,19,26,22,11,24,0,3,1,1,54,0FFh ; ЦЕЛЬ 100, БИПЛАН 200,
    dw 0A036h
    db 30,27,25,13,16,24,39,0,6,1,1,54,0,21,25,27,25,13,11,0,23,19,24,30,28,0,3,1,1,45,0FFh ; УРОВЕНЬ 500, КОРОВА МИНУС 200.
    dw 0A02Ah
    db 18,11,0,5,0,30,27,25,13,24,42,0,43,0,16,36,16,0,25,15,19,24,0,28,11,23,25,22,16,29,45,0FFh ; ЗА 4 УРОВНЯ - ЕЩЕ ОДИН САМОЛЕТ.
    dw 0C207h
    db 26,27,25,12,16,22,0,43,0,15,11,22,39,35,16,54,0,11,27,3,0,43,0,23,16,24,41,0FFh ; ПРОБЕЛ - ДАЛЬШЕ, АР2 - МЕНЮ
    dw 0
t_help2:
    dw 0C0F6h
    db 19,24,28,29,27,30,21,33,19,42,0,3,47,5,46,0,13,18,22,16,29,54,0,26,25,28,11,15,21,11,0FFh ; ИНСТРУКЦИЯ 2/4: ВЗЛЕТ, ПОСАДКА
    dw 0C0DEh
    db 13,18,22,16,29,0FFh ; ВЗЛЕТ
    dw 0A0D2h
    db 15,11,20,0,26,25,22,24,38,20,0,14,11,18,54,0,34,16,27,16,18,0,3,0,28,16,21,30,24,15,38,0FFh ; ДАЙ ПОЛНЫЙ ГАЗ, ЧЕРЕЗ 2 СЕКУНДЫ
    dw 0A0C6h
    db 13,25,18,39,23,19,0,35,29,30,27,13,11,22,0,24,11,0,28,16,12,42,45,0FFh ; ВОЗЬМИ ШТУРВАЛ НА СЕБЯ.
    dw 0C0AEh
    db 26,25,28,11,15,21,11,0FFh ; ПОСАДКА
    dw 0A0A2h
    db 2,0,28,24,19,17,11,20,28,42,0,21,0,28,13,25,16,23,30,0,11,24,14,11,27,30,0FFh ; 1 СНИЖАЙСЯ К СВОЕМУ АНГАРУ
    dw 0A096h
    db 3,0,14,11,18,0,24,16,0,12,25,22,39,35,16,0,26,25,22,25,13,19,24,38,0FFh ; 2 ГАЗ НЕ БОЛЬШЕ ПОЛОВИНЫ
    dw 0A08Ah
    db 4,0,21,25,22,16,28,11,0,13,24,19,18,54,0,24,25,28,0,26,25,34,29,19,0,27,25,13,24,25,0FFh ; 3 КОЛЕСА ВНИЗ, НОС ПОЧТИ РОВНО
    dw 0A07Eh
    db 5,0,26,25,28,22,16,0,21,11,28,11,24,19,42,0,30,12,16,27,19,0,14,11,18,0FFh ; 4 ПОСЛЕ КАСАНИЯ УБЕРИ ГАЗ
    dw 0A072h
    db 6,0,15,16,27,17,19,0,29,25,27,23,25,18,0,15,25,0,25,28,29,11,24,25,13,21,19,0FFh ; 5 ДЕРЖИ ТОРМОЗ ДО ОСТАНОВКИ
    dw 0C05Ah
    db 24,11,0,28,29,25,42,24,21,16,0FFh ; НА СТОЯНКЕ
    dw 0A04Eh
    db 15,25,23,11,0,26,25,26,25,22,24,42,29,28,42,0,29,25,26,22,19,13,25,54,0,12,25,23,12,38,54,0FFh ; ДОМА ПОПОЛНЯТСЯ ТОПЛИВО, БОМБЫ,
    dw 0A042h
    db 26,11,29,27,25,24,38,0,19,0,12,27,25,24,42,45,0,21,22,11,13,19,35,11,0FFh ; ПАТРОНЫ И БРОНЯ. КЛАВИША
    dw 0A036h
    db 26,16,27,16,13,25,27,25,29,11,0,27,11,18,13,16,27,24,16,29,0,28,11,23,25,22,16,29,45,0FFh ; ПЕРЕВОРОТА РАЗВЕРНЕТ САМОЛЕТ.
    dw 0A02Ah
    db 29,25,26,22,19,13,11,0,24,16,29,0,13,15,11,22,19,0,43,0,25,24,0,26,25,29,16,27,42,24,45,0FFh ; ТОПЛИВА НЕТ ВДАЛИ - ОН ПОТЕРЯН.
    dw 0C207h
    db 26,27,25,12,16,22,0,43,0,15,11,22,39,35,16,54,0,11,27,3,0,43,0,23,16,24,41,0FFh ; ПРОБЕЛ - ДАЛЬШЕ, АР2 - МЕНЮ
    dw 0
t_help3:
    dw 0C0F6h
    db 19,24,28,29,27,30,21,33,19,42,0,4,47,5,46,0,12,25,20,0FFh ; ИНСТРУКЦИЯ 3/4: БОЙ
    dw 0C0DEh
    db 26,19,22,25,29,11,17,0FFh ; ПИЛОТАЖ
    dw 0A0D2h
    db 26,16,29,22,42,46,0,15,16,27,17,19,0,35,29,30,27,13,11,22,0,24,11,0,28,16,12,42,45,0FFh ; ПЕТЛЯ: ДЕРЖИ ШТУРВАЛ НА СЕБЯ.
    dw 0A0C6h
    db 22,16,29,19,35,39,0,13,13,16,27,32,0,21,25,22,16,28,11,23,19,0,43,0,24,11,17,23,19,0FFh ; ЛЕТИШЬ ВВЕРХ КОЛЕСАМИ - НАЖМИ
    dw 0A0BAh
    db 26,16,27,16,13,25,27,25,29,45,0,26,25,29,16,27,42,22,0,28,21,25,27,25,28,29,39,0,43,0FFh ; ПЕРЕВОРОТ. ПОТЕРЯЛ СКОРОСТЬ -
    dw 0A0AEh
    db 25,26,30,28,29,19,0,24,25,28,0,19,0,15,25,12,11,13,39,0,14,11,18,45,0FFh ; ОПУСТИ НОС И ДОБАВЬ ГАЗ.
    dw 0C096h
    db 25,27,30,17,19,16,0FFh ; ОРУЖИЕ
    dw 0A08Ah
    db 12,25,23,12,11,0,22,16,29,19,29,0,13,26,16,27,16,15,0,13,23,16,28,29,16,0,28,0FFh ; БОМБА ЛЕТИТ ВПЕРЕД ВМЕСТЕ С
    dw 0A07Eh
    db 28,11,23,25,22,16,29,25,23,46,0,12,27,25,28,11,20,0,18,11,27,11,24,16,16,45,0FFh ; САМОЛЕТОМ: БРОСАЙ ЗАРАНЕЕ.
    dw 0A072h
    db 33,16,22,39,0,23,25,17,24,25,0,27,11,28,28,29,27,16,22,42,29,39,0FFh ; ЦЕЛЬ МОЖНО РАССТРЕЛЯТЬ
    dw 0A066h
    db 19,18,0,26,30,22,16,23,16,29,11,0,24,11,0,26,19,21,19,27,25,13,11,24,19,19,45,0FFh ; ИЗ ПУЛЕМЕТА НА ПИКИРОВАНИИ.
    dw 0C04Eh
    db 25,26,11,28,24,25,28,29,19,0FFh ; ОПАСНОСТИ
    dw 0A042h
    db 29,11,27,11,24,0,14,30,12,19,29,0,25,12,11,0,28,11,23,25,22,16,29,11,45,0FFh ; ТАРАН ГУБИТ ОБА САМОЛЕТА.
    dw 0A036h
    db 23,30,18,38,21,11,0,30,28,21,25,27,19,22,11,28,39,0,43,0,13,27,11,14,0,12,22,19,18,21,25,45,0FFh ; МУЗЫКА УСКОРИЛАСЬ - ВРАГ БЛИЗКО.
    dw 0C207h
    db 26,27,25,12,16,22,0,43,0,15,11,22,39,35,16,54,0,11,27,3,0,43,0,23,16,24,41,0FFh ; ПРОБЕЛ - ДАЛЬШЕ, АР2 - МЕНЮ
    dw 0
t_help4:
    dw 0C0F6h
    db 19,24,28,29,27,30,21,33,19,42,0,5,47,5,46,0,30,27,25,13,24,19,0FFh ; ИНСТРУКЦИЯ 4/4: УРОВНИ
    dw 0A0DEh
    db 2,43,3,0,0,0,0,25,15,19,24,0,13,27,11,14,54,0,18,16,24,19,29,21,19,0,23,25,22,34,11,29,0FFh ; 1-2    ОДИН ВРАГ, ЗЕНИТКИ МОЛЧАТ
    dw 0A0D2h
    db 4,43,6,0,0,0,0,15,13,11,0,13,27,11,14,11,0,19,0,18,16,24,19,29,21,19,0FFh ; 3-5    ДВА ВРАГА И ЗЕНИТКИ
    dw 0A0C6h
    db 7,43,10,0,0,0,0,29,27,19,0,13,27,11,14,11,0FFh ; 6-9    ТРИ ВРАГА
    dw 0A0BAh
    db 2,1,43,2,6,0,0,34,16,29,38,27,16,54,0,13,28,16,0,12,38,28,29,27,16,16,0FFh ; 10-15  ЧЕТЫРЕ, ВСЕ БЫСТРЕЕ
    dw 0A0AEh
    db 2,7,0,0,0,0,0,28,11,23,38,16,0,18,22,38,16,0,11,28,38,0FFh ; 16     САМЫЕ ЗЛЫЕ АСЫ
    dw 0A0A2h
    db 33,16,22,16,20,0,28,0,30,27,25,13,24,16,23,0,12,25,22,39,35,16,46,0,9,0,43,0,2,10,45,0FFh ; ЦЕЛЕЙ С УРОВНЕМ БОЛЬШЕ: 8 - 19.
    dw 0A096h
    db 28,0,2,2,43,14,25,0,30,27,25,13,24,42,0,13,27,11,14,19,0,29,11,27,11,24,42,29,45,0FFh ; С 11-ГО УРОВНЯ ВРАГИ ТАРАНЯТ.
    dw 0C07Eh
    db 28,25,13,16,29,38,0FFh ; СОВЕТЫ
    dw 0A072h
    db 24,11,34,19,24,11,20,0,28,0,12,22,19,17,24,19,32,0,33,16,22,16,20,45,0FFh ; НАЧИНАЙ С БЛИЖНИХ ЦЕЛЕЙ.
    dw 0A066h
    db 22,16,29,19,0,15,25,23,25,20,54,0,26,25,21,11,0,29,25,26,22,19,13,11,0FFh ; ЛЕТИ ДОМОЙ, ПОКА ТОПЛИВА
    dw 0A05Ah
    db 12,25,22,39,35,16,0,34,16,29,13,16,27,29,19,45,0FFh ; БОЛЬШЕ ЧЕТВЕРТИ.
    dw 0A04Eh
    db 18,16,24,19,29,21,19,0,12,25,23,12,19,0,28,0,13,38,28,25,29,38,45,0FFh ; ЗЕНИТКИ БОМБИ С ВЫСОТЫ.
    dw 0A042h
    db 13,27,11,14,0,24,11,0,32,13,25,28,29,16,0,43,0,30,32,25,15,19,0,26,16,29,22,16,20,45,0FFh ; ВРАГ НА ХВОСТЕ - УХОДИ ПЕТЛЕЙ.
    dw 0C207h
    db 26,27,25,12,16,22,0,43,0,15,11,22,39,35,16,54,0,11,27,3,0,43,0,23,16,24,41,0FFh ; ПРОБЕЛ - ДАЛЬШЕ, АР2 - МЕНЮ
    dw 0
helps: dw t_help1,t_help2,t_help3,t_help4
t_keys:
    dw 0CBF0h
    db 30,26,27,11,13,22,16,24,19,16,0FFh ; УПРАВЛЕНИЕ
    dw 0A2C8h
    db 35,29,30,27,13,11,22,0,24,11,0,28,16,12,42,0FFh ; ШТУРВАЛ НА СЕБЯ
    dw 0A2BCh
    db 35,29,30,27,13,11,22,0,25,29,0,28,16,12,42,0FFh ; ШТУРВАЛ ОТ СЕБЯ
    dw 0A2B0h
    db 14,11,18,0,23,16,24,39,35,16,0FFh ; ГАЗ МЕНЬШЕ
    dw 0A2A4h
    db 14,11,18,0,12,25,22,39,35,16,0FFh ; ГАЗ БОЛЬШЕ
    dw 0A298h
    db 26,30,22,16,23,16,29,0FFh ; ПУЛЕМЕТ
    dw 0A28Ch
    db 12,25,23,12,11,0FFh ; БОМБА
    dw 0A280h
    db 26,16,27,16,13,25,27,25,29,0FFh ; ПЕРЕВОРОТ
    dw 0A274h
    db 29,25,27,23,25,18,0FFh ; ТОРМОЗ
    dw 0A268h
    db 23,30,18,38,21,11,47,23,25,29,25,27,0FFh ; МУЗЫКА/МОТОР
    dw 0C248h
    db 2,0,43,0,24,11,18,24,11,34,19,29,39,0,21,22,11,13,19,35,19,0,18,11,24,25,13,25,0FFh ; 1 - НАЗНАЧИТЬ КЛАВИШИ ЗАНОВО
    dw 0C23Ah
    db 3,0,43,0,13,16,27,24,30,29,39,0,19,28,32,25,15,24,38,16,0FFh ; 2 - ВЕРНУТЬ ИСХОДНЫЕ
    dw 0C22Ch
    db 26,27,25,12,16,22,0,43,0,23,16,24,41,0FFh ; ПРОБЕЛ - МЕНЮ
    dw 0
t_ask:
    dw 0C21Ah
    db 24,11,17,23,19,0,24,25,13,30,41,0,21,22,11,13,19,35,30,0FFh ; НАЖМИ НОВУЮ КЛАВИШУ
    dw 0C20Eh
    db 11,27,3,0,43,0,25,29,23,16,24,11,0FFh ; АР2 - ОТМЕНА
    dw 0
t_hall:
    dw 0CBF0h
    db 18,11,22,0,28,22,11,13,38,0FFh ; ЗАЛ СЛАВЫ
    dw 0AAE0h
    db 24,11,81,81,0,25,82,0,82,11,23,16,0FFh ; HALL OF FAME
    dw 0C2C8h
    db 23,16,28,29,25,0,26,19,22,25,29,0,0,0,0,0,25,34,21,19,0,0,0,30,27,25,13,16,24,39,0FFh ; МЕСТО ПИЛОТ     ОЧКИ   УРОВЕНЬ
    dw 0
t_hall1:
    dw 0C220h
    db 26,27,25,12,16,22,0,43,0,23,16,24,41,0FFh ; ПРОБЕЛ - МЕНЮ
    dw 0
t_name1:
    dw 0C22Ch
    db 24,25,13,38,20,0,27,16,21,25,27,15,44,0,13,13,16,15,19,0,19,23,42,0FFh ; НОВЫЙ РЕКОРД! ВВЕДИ ИМЯ
    dw 0A21Eh
    db 13,21,0,43,0,14,25,29,25,13,25,54,0,18,12,0,43,0,28,29,16,27,16,29,39,0FFh ; ВК - ГОТОВО, ЗБ - СТЕРЕТЬ
    dw 0
t_menu:
    dw 0C398h
    db 13,25,18,15,30,35,24,38,20,0,12,25,20,0,15,22,42,0,13,16,21,29,25,27,11,0FFh ; ВОЗДУШНЫЙ БОЙ ДЛЯ ВЕКТОРА
    dw 0A984h
    db 2,0,24,25,13,11,42,0,19,14,27,11,0FFh ; 1 НОВАЯ ИГРА
    dw 0A976h
    db 3,0,30,26,27,11,13,22,16,24,19,16,0FFh ; 2 УПРАВЛЕНИЕ
    dw 0A968h
    db 4,0,18,11,22,0,28,22,11,13,38,0FFh ; 3 ЗАЛ СЛАВЫ
    dw 0A95Ah
    db 5,0,19,24,28,29,27,30,21,33,19,42,0FFh ; 4 ИНСТРУКЦИЯ
    dw 0C344h
    db 27,16,21,25,27,15,0FFh ; РЕКОРД
    dw 0C32Eh
    db 13,38,12,25,27,46,0,48,0,49,0,26,27,25,12,16,22,0,19,22,19,0,2,43,5,0FFh ; ВЫБОР: ↑ ↓ ПРОБЕЛ ИЛИ 1-4
    dw 0A410h
    db 11,55,56,57,58,46,0,26,59,55,60,61,0,21,59,63,64,65,59,66,57,55,0,78,0FFh ; Автор: Павел Камышанов &
    dw 0A007h
    db 28,70,59,71,72,60,0,73,74,75,60,0,28,57,72,74,76,77,0,3,1,3,8,0,67,57,68,0,79,69,80,0FFh ; Claude Vibe Coding 2027 год (c)
    dw 0
kchr: ; код клавиши (ряд*8+бит) -> знак шрифта или 200+номер имени
    db 200,201,202,203,50,48,51,49
    db 204,205,206,207,208,209,210,211
    db 1,2,3,4,5,6,7,8
    db 9,10,46,83,54,43,45,47
    db 41,11,12,33,15,16,31,14
    db 32,19,20,21,22,23,24,25
    db 26,42,27,28,29,30,17,13
    db 39,38,18,35,40,36,34,212
    db 213,214,215
knames:
    db 29,11,12,0FFh ; ТАБ
    db 26,28,0FFh ; ПС
    db 13,21,0FFh ; ВК
    db 18,12,0FFh ; ЗБ
    db 15,25,23,0FFh ; ДОМ
    db 28,29,27,0FFh ; СТР
    db 11,27,3,0FFh ; АР2
    db 82,2,0FFh ; F1
    db 82,3,0FFh ; F2
    db 82,4,0FFh ; F3
    db 82,5,0FFh ; F4
    db 82,6,0FFh ; F5
    db 26,27,25,12,16,22,0FFh ; ПРОБЕЛ
    db 28,28,0FFh ; СС
    db 30,28,0FFh ; УС
    db 27,30,28,0FFh ; РУС
codeend: ; дальше - только для запуска, после копирования перекрывается
initdat:
hmap: ; высоты через 8 точек
    db 40,37,31,28,24,22,22,22,20,20,20,20,20,20,20,20
    db 20,20,20,20,20,20,20,20,20,20,20,20,20,20,20,20
    db 20,23,26,27,31,34,34,36,38,38,38,38,38,38,37,33
    db 32,30,30,30,30,30,30,30,30,30,30,30,30,36,43,49
    db 56,62,65,68,69,72,72,72,72,72,66,60,54,48,48,48
    db 48,48,48,48,48,48,48,48,54,61,67,74,80,85,89,92
    db 92,92,92,92,92,84,76,68,60,58,55,52,52,52,52,52
    db 52,52,52,52,52,52,52,52,52,52,52,52,52,52,52,45
    db 38,31,24,20,19,16,16,16,16,16,16,21,25,32,36,36
    db 36,36,36,36,36,36,36,36,36,36,36,32,30,26,26,26
    db 26,26,33,40,47,54,61,68,72,75,78,78,78,78,78,78
    db 78,78,78,78,78,78,78,72,65,58,52,50,47,46,46,46
    db 46,46,46,46,46,46,46,46,46,46,46,46,43,38,34,34
    db 34,34,34,34,34,34,34,34,34,34,40,47,53,60,66,68
    db 71,74,74,74,74,74,66,59,52,44,43,40,40,40,40,40
    db 40,44,49,55,58,63,68,69,69,72,72,66,62,56,50,46
sprites: ; 16 углов + 4 взрыва, строки снизу вверх
    db 0,0,0,48,0,112,0,32,3,240,0,51,0,19,31,255,255,255,231,255,230,19,192,19,0,48,3,248,0,0,0,0
    db 0,0,0,48,0,112,0,32,0,0,0,19,0,19,0,15,0,15,6,15,6,19,0,19,0,16,0,0,0,0,0,0
    db 0,0,0,0,0,8,0,28,1,220,96,120,252,24,255,145,199,249,134,255,4,126,0,94,14,68,3,196,0,224,0,0
    db 0,0,0,0,0,8,0,28,0,28,0,0,0,0,0,17,4,9,6,15,4,30,0,94,0,68,0,68,0,0,0,0
    db 0,0,0,0,0,0,112,0,248,192,252,110,135,62,7,152,15,220,5,240,48,241,24,250,13,188,7,24,3,16,1,32
    db 0,0,0,0,0,0,0,0,0,0,0,14,0,14,4,0,12,16,4,16,0,17,0,186,1,188,1,24,0,16,0,32
    db 0,0,28,0,124,0,126,0,6,0,3,32,7,48,15,150,37,159,49,218,17,232,19,224,28,224,8,252,8,112,1,192
    db 0,0,0,0,0,0,0,0,0,0,0,0,4,0,12,6,4,7,0,2,0,32,3,32,4,224,0,252,0,112,1,192
    db 15,0,15,0,7,0,1,128,1,128,7,128,39,144,35,144,35,144,35,148,51,190,63,246,35,128,3,128,15,224,15,224
    db 0,0,0,0,0,0,0,0,0,0,6,0,6,0,0,0,0,0,0,4,0,14,28,102,3,128,3,128,15,224,15,224
    db 3,192,1,224,0,224,0,192,16,192,23,192,51,128,33,144,99,144,127,48,71,32,15,248,15,124,62,24,14,0,3,128
    db 0,0,0,0,0,0,0,0,0,0,7,0,2,0,0,0,0,0,56,0,0,0,12,152,15,28,62,24,14,0,3,128
    db 0,112,0,56,4,56,12,56,25,48,51,224,97,192,243,192,31,144,15,48,158,96,127,192,57,224,17,96,8,96,4,0
    db 0,0,0,0,0,0,0,0,1,0,3,128,0,0,48,0,24,0,0,0,152,0,127,0,56,96,16,96,8,96,4,0
    db 0,0,0,12,3,12,30,14,112,142,17,222,8,248,143,224,191,128,254,0,124,96,99,192,39,0,33,128,3,128,1,0
    db 0,0,0,0,0,0,0,0,0,128,17,192,8,0,136,0,176,0,240,0,124,0,96,0,32,0,33,128,3,128,1,0
    db 0,0,0,0,31,192,12,0,200,3,200,103,255,231,255,255,255,248,200,0,204,0,15,192,4,0,14,0,12,0,0,0
    db 0,0,0,0,0,0,8,0,200,0,200,96,240,96,240,0,240,0,200,0,200,0,0,0,4,0,14,0,12,0,0,0
    db 0,0,7,0,35,192,34,112,122,0,126,32,255,97,159,227,137,255,24,63,30,6,59,128,56,0,16,0,0,0,0,0
    db 0,0,0,0,34,0,34,0,122,0,120,32,240,96,144,32,136,0,0,0,0,0,56,0,56,0,16,0,0,0,0,0
    db 4,128,8,192,24,224,61,176,95,24,143,12,15,160,59,240,25,224,124,225,118,63,3,31,0,14,0,0,0,0,0,0
    db 4,0,8,0,24,128,61,128,93,0,136,0,8,32,8,48,0,32,112,0,112,0,0,0,0,0,0,0,0,0,0,0
    db 3,128,14,16,63,16,7,56,7,200,23,136,91,140,249,164,105,240,12,224,4,192,0,96,0,126,0,62,0,56,0,0
    db 3,128,14,0,63,0,7,32,4,192,4,0,64,0,224,32,96,48,0,32,0,0,0,0,0,0,0,0,0,0,0,0
    db 7,240,7,240,1,192,1,196,111,252,125,204,41,196,9,196,9,196,9,228,1,224,1,128,1,128,0,224,0,240,0,240
    db 7,240,7,240,1,192,1,192,102,56,112,0,32,0,0,0,0,0,0,96,0,96,0,0,0,0,0,0,0,0,0,0
    db 1,192,0,112,24,124,62,240,31,240,4,226,12,254,9,198,9,132,1,204,3,232,3,8,3,0,7,0,7,128,3,192
    db 1,192,0,112,24,124,56,240,25,48,0,0,0,28,0,0,0,0,0,64,0,224,0,0,0,0,0,0,0,0,0,0
    db 0,32,6,16,6,136,7,156,3,254,6,121,12,240,9,248,3,207,3,134,7,204,12,152,28,48,28,32,28,0,14,0
    db 0,32,6,16,6,8,6,28,0,254,0,25,0,0,0,24,0,12,0,0,1,192,0,128,0,0,0,0,0,0,0,0
    db 0,128,1,192,1,132,0,228,3,198,6,62,0,127,1,253,7,241,31,16,123,136,113,14,112,120,48,192,48,0,0,0
    db 0,128,1,192,1,132,0,4,0,6,0,62,0,15,0,13,0,17,0,16,3,136,1,0,0,0,0,0,0,0,0,0
    db 0,0,0,0,0,0,0,0,0,0,3,128,7,192,7,224,7,224,3,224,1,192,0,0,0,0,0,0,0,0,0,0
    db 0,0,0,0,0,0,0,0,7,0,12,64,8,48,8,16,8,16,12,16,2,32,3,128,0,0,0,0,0,0,0,0
    db 0,0,0,0,0,0,0,0,0,0,1,128,3,192,7,224,3,224,7,192,3,128,0,0,0,0,0,0,0,0,0,0
    db 0,0,0,0,3,224,7,224,15,240,62,120,60,60,56,28,28,30,24,60,28,124,63,240,31,224,15,224,0,128,0,0
    db 7,0,31,96,54,224,124,112,56,56,16,28,25,28,49,140,225,132,176,142,56,30,84,62,15,24,5,240,3,176,0,112
    db 7,0,31,96,54,224,125,112,62,248,31,252,30,124,62,124,254,116,189,126,63,62,87,254,15,184,5,240,3,176,0,112
    db 0,64,0,208,10,96,24,224,64,144,117,200,139,64,162,128,46,134,58,244,3,64,16,4,7,188,1,192,0,0,0,0
    db 0,64,0,208,10,96,24,224,64,144,117,200,139,64,162,128,46,134,58,244,3,64,16,4,7,188,1,192,0,0,0,0
bldgfx:
    db 192,3,192,3,192,3,192,3,192,3,192,3,192,3,255,255,255,255,127,254,63,252,15,244,0,4,0,6,0,7,0,6
    db 253,31,147,25,147,25,255,255,255,255,146,73,146,73,255,255,103,255,103,220,102,204,102,68,102,0,102,0,102,0,102,0
    db 102,102,255,255,255,255,128,1,255,255,255,255,159,255,159,255,159,255,255,255,127,254,63,252,15,240,0,0,0,0,0,0
    db 127,198,127,198,76,228,76,228,127,254,127,254,76,204,76,204,255,255,255,255,127,254,48,0,32,0,32,0,0,0,0,0
    db 109,182,146,73,255,255,127,254,31,240,15,224,7,192,1,128,0,192,0,96,0,48,0,24,0,12,0,6,0,0,0,0
    db 34,32,34,32,51,48,63,240,191,240,163,30,103,159,63,246,0,7,0,5,0,0,0,0,0,0,0,0,0,0,0,0
    db 255,255,255,255,126,254,118,92,100,12,96,8,64,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0
    db 0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0
hallrom: ; имя 8 знаков, очки BCD 3 байта, уровень
    db 42,28,29,27,16,12,0,0,000h,080h,000h ;  ЯСТРЕБ  
    db 8
    db 28,25,21,25,22,0,0,0,000h,065h,000h ;  СОКОЛ   
    db 7
    db 28,29,27,19,17,0,0,0,000h,050h,000h ;  СТРИЖ   
    db 6
    db 34,11,20,21,11,0,0,0,000h,040h,000h ;  ЧАЙКА   
    db 5
    db 14,27,11,34,0,0,0,0,000h,030h,000h ;  ГРАЧ    
    db 4
    db 13,25,27,25,12,16,20,0,000h,020h,000h ;  ВОРОБЕЙ 
    db 3
    db 28,19,24,19,33,11,0,0,000h,012h,000h ;  СИНИЦА  
    db 2
    db 26,29,16,24,16,33,0,0,000h,005h,000h ;  ПТЕНЕЦ  
    db 1
initend:
;--------------------------------------------------------------
; Переменные
;--------------------------------------------------------------
planes  equ VARS+0      ; 5*16
slots   equ VARS+60h    ; 9*8
mdots   equ VARS+0B0h   ; 5*4
expl    equ VARS+0C8h   ; 4*4
ZLEV    equ VARS
tcol    equ VARS+100h   ; NB столбцов, NB видов
ttype   equ tcol+NB
lv      equ VARS+140h   ; сбрасываются в начале уровня
bdirty  equ lv+0        ; здание изменилось
wtim    equ lv+1        ; пауза конца уровня
thrt    equ lv+2        ; автоповтор газа
ftick   equ lv+3        ; доля расхода топлива
tleft   equ lv+4        ; осталось целей
cT0     equ lv+5        ; газ игрока для панели
kold    equ lv+6        ; действия прошлого такта
kedge   equ lv+7        ; только что нажатые
want    equ lv+8        ; желаемый курс
aidist  equ lv+9        ; расстояние до цели
vdx     equ lv+10       ; сдвиг по X за такт
vdy     equ lv+12       ; сдвиг по Y за такт
hudn    equ lv+14       ; номер поля панели
ZLEND   equ VARS+1FFh
gv      equ VARS+200h
cX      equ gv+0        ; X самолёта
cY      equ gv+2        ; Y самолёта
cA      equ gv+4        ; угол
cV      equ gv+5        ; скорость
cT      equ gv+6        ; газ
cS      equ gv+7        ; состояние
cF      equ gv+8        ; переворот
cGun      equ gv+9      ; пауза огня
cR      equ gv+10       ; пауза поворота
cH      equ gv+11       ; район врага
cW      equ gv+12       ; ожидание / скорость падения
nA      equ gv+16       ; адрес картинки
nH      equ gv+18       ; столбец
nL      equ gv+19       ; строка
nM      equ gv+20       ; режим
xA      equ gv+21       ; адрес данных
xH      equ gv+23       ; столбец
xL      equ gv+24       ; строка
xM      equ gv+25       ; режим
xB      equ gv+26       ; плоскость
xN      equ gv+27       ; осталось столбцов
prlf    equ gv+28       ; жизнь, тип, X, Y, dX, dY подряд
prx     equ gv+30       ; X снаряда
pry     equ gv+32       ; Y снаряда
prdx    equ gv+34       ; скорость по X
prdy    equ gv+36       ; скорость по Y
ptyp    equ gv+38       ; тип снаряда
ptyp1   equ gv+39       ; тип выстрела
pcur    equ gv+40       ; запись снаряда
pidx    equ gv+42       ; номер самолёта
tv      equ gv+43       ; скорость для cosv
t1      equ gv+44
t2      equ gv+46
t3      equ gv+47
savsp   equ gv+48       ; сохранённый SP
camx    equ gv+50       ; левый край экрана в мире
told    equ gv+52       ; таблица баз прошлого кадра
bhn     equ gv+58       ; новый столбец камеры
bho     equ gv+59       ; старый столбец камеры
bshn    equ gv+60       ; сдвиг зданий
frm     equ gv+61       ; счётчик кадров
last    equ gv+62       ; кадр начала такта
keys    equ gv+63       ; действия игрока
ishl    equ gv+64
seed    equ gv+66       ; датчик случайных чисел
engon   equ gv+68       ; тон мотора, 0 - тихо
engp    equ gv+69       ; мотор звучал
sfx1    equ gv+70       ; эффект канала 1
sfx2    equ gv+73       ; эффект канала 2
fuel    equ gv+76       ; топливо
ammo    equ gv+77       ; патроны BCD
bombs   equ gv+78       ; бомбы
phit    equ gv+79       ; броня
lives   equ gv+80       ; запас самолётов
level   equ gv+81       ; уровень
score   equ gv+82       ; счёт BCD
over    equ gv+88       ; признак конца игры
tx      equ gv+90
n1      equ gv+91       ; внешний счётчик
n2      equ gv+92       ; сдвиг / столбец
pt      equ gv+93       ; указатель таблицы
pd      equ gv+95       ; указатель приёмника
ps      equ gv+97       ; указатель источника
hbuf    equ gv+100
mv      equ VARS+280h   ; музыка
mtempo  equ mv+0        ; кадров на шаг
msong   equ mv+1        ; начало мелодии
mbass   equ mv+3        ; рисунок баса
mdrum   equ mv+5        ; ударные
mfill   equ mv+7        ; сбивка
mstab   equ mv+9        ; рисунок аккордов
mbar    equ mv+11       ; следующий такт
mlead   equ mv+13       ; ноты такта
mdr     equ mv+15       ; ударные этого такта
mroot   equ mv+17       ; тоника, лад
mbarn   equ mv+19       ; номер такта
mstep   equ mv+20       ; шаг 0-15
mcnt    equ mv+21       ; кадров до шага
mwant   equ mv+22       ; нужный стиль
mcur    equ mv+23       ; текущий стиль
muson   equ mv+24       ; музыка идёт
musoff  equ mv+25       ; выключена игроком
mkold   equ mv+26       ; клавиша музыки была нажата
lnote   equ mv+27       ; нота мелодии
ldirt   equ mv+28       ; обновить мелодию
latt    equ mv+29       ; кадр атаки
bnote   equ mv+30       ; нота баса
bdirt   equ mv+31       ; обновить бас
dkind   equ mv+32       ; вид удара
dcnt    equ mv+33       ; кадр удара
scnt    equ mv+34       ; кадры аккорда
mhold   equ mv+35       ; выдержка стиля
demo    equ mv+36       ; идёт заставка
tdir    equ mv+37       ; курс заставки
hudalt  equ mv+38       ; чёт/нечет такта
pbuf    equ hbuf+16     ; 8 строк узора
npat    equ mv+39       ; число узоров
lastp   equ mv+40       ; последний узор
lp      equ mv+41       ; параметры уровня (8 байт)
nfoe    equ lp+0        ; врагов на уровне
lpthr   equ lp+1        ; газ врагов
lpturn  equ lp+2        ; тактов на поворот врага
lpfire  equ lp+3        ; пауза стрельбы врага
lpresp  equ lp+4        ; пауза возрождения врага
lpflak  equ lp+5        ; частота зениток
lpagg   equ lp+6        ; дальность обнаружения
lpmisc  equ lp+7        ; палитра и таран
lpram   equ mv+49       ; разрешён таран
palsel  equ mv+50       ; время суток
pcol    equ mv+52       ; 4 цвета уровня и постоянный 0
mbuf    equ mv+66
mtim    equ mv+59       ; показ номера уровня
msel    equ mv+60       ; пункт меню
tkey    equ mv+61       ; клавиша прошлого такта
keyt    equ mv+62       ; собираемый байт
kn      equ mv+63       ; номер строки
hrow    equ mv+64       ; место в таблице
hpos    equ mv+65       ; позиция в имени
hall    equ VARS+300h   ; 8 записей по 12: имя 8, очки 3, уровень 1
kmat    equ VARS+360h   ; 9 рядов клавиатуры
kbind   equ VARS+36Ah   ; коды клавиш действий
kbr     equ VARS+374h   ; ряд
kbm     equ VARS+37Dh   ; маска (= kbr+9)
kbnew   equ VARS+388h

