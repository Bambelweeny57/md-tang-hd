; The menu: lists the SD card's folders and games, loads one into memory and starts it. It only reads the card.
; Runs on the console's own 68000; fpga/console/boot.v is the hardware. Made into menu.hex by tools/menu.py
; a4 VDP data, a5 VDP control, a6 the menu's hardware, always. Routines change d0-d2/a0-a1, others only if they say so.

SPI     = 0                     ; from a6
CTRL    = 2
DEST    = 4
BLOCK   = 8
CART    = 10
GO      = 12
SAY     = 14
LINES   = 14                    ; of the list on the screen, 12 points each: every other one is on
                                ; plane B, 4 points lower. Row + 64 is plane B
TOP     = 4                     ; its first row
PLANE   = $c000
SHOW    = $400000               ; the game's place in memory
SAVES   = $9f0000               ; battery memory's

        org $ff0000
pool:   ds.b $a000              ; entries: kind.b, 0, cluster.l, size.l, name in capitals, 0
list:   ds.l 1024               ; where they are, in order
ENTRIES = 1024
fatbuf: ds.b 512
buf:    ds.b 512
lname:  ds.b 262                ; a long name as it comes together
path:   ds.l 32                 ; the folders above: cluster, line, first line shown
dest:   ds.l 1                  ; where the next block goes
count:  ds.w 1
games:  ds.w 1                  ; what is shown; saves come after them
sel:    ds.w 1
first:  ds.w 1
depth:  ds.w 1
haslong: ds.w 1
free:   ds.l 1                  ; the pool's next place
dir:    ds.l 1                  ; this folder's cluster
fatat:  ds.l 1                  ; which block fatbuf has
fat0:   ds.l 1                  ; first block of the table, of the clusters
data0:  ds.l 1
shift:  ds.w 1                  ; blocks in a cluster, as a power of 2
bytes:  ds.w 1                  ; the card counts in bytes, not blocks
pad:    ds.w 1
held:   ds.w 1
conf:   ds.b 12
message: ds.l 1

        org 0
        dc.l $01000000, start
        org 8
        dc.l oops,oops,oops,oops,oops,oops,oops,oops,oops,oops
        org $60
        dc.l oops,oops,oops,oops,none,oops,none,oops
        org $80
        dc.b "MD-TANG-HD MENU "

none:   rte
oops:   lea $c00004,a5
        lea $c00000,a4
        lea $a15000,a6
        lea $1000000,sp
        lea t_oops,a0
        bra fatal

start:  move.w #$2700,sr
        lea $c00004,a5
        lea $c00000,a4
        lea $a15000,a6
        moveq #0,d0
        lea $ff0000,a0
        move.w #$3fff,d1
.ram:   move.l d0,(a0)+
        dbra d1,.ram
        move.b #$40,$a10009         ; TH of both pads
        move.b #$40,$a1000b
        lea t_regs(pc),a0
        moveq #18,d1
.regs:  move.w (a0)+,(a5)
        dbra d1,.regs
        move.l #$40000000,(a5)      ; all of the video memory
        move.w #$7fff,d1
.vram:  move.w d0,(a4)
        dbra d1,.vram
        move.l #$40000010,(a5)
        move.l #$fffc,(a4)
        move.l #$c0000000,(a5)
        lea t_pal(pc),a0
        moveq #47,d1
.pal:   move.w (a0)+,(a4)
        dbra d1,.pal
        move.l #$44000000,(a5)      ; letters: tile 20 (hex) on. Colour 1, and from tile 60 on colour 1 on 2
        moveq #0,d5
.fonts: lea font,a0
        move.w #511,d1
.font:  move.b (a0)+,d2
        moveq #0,d3
        moveq #7,d4
.bit:   lsl.l #4,d3
        add.b d2,d2
        bcc .back
        addq.l #1,d3
        bra .off
.back:  add.l d5,d3
.off:   dbra d4,.bit
        move.l d3,(a4)
        dbra d1,.font
        addq.w #2,d5
        cmp.w #2,d5
        beq .fonts
        move.w #$8174,(a5)          ; show it
        lea t_name(pc),a0
        moveq #1,d0
        moveq #1,d1
        move.w #$4000,d2
        bsr puts
        lea t_start(pc),a0
        bsr say

again:  bsr mount
        tst.l d0
        bne fail
        clr.w depth
        bsr read_dir
        tst.l d0
        bne fail
        ; straight into GAMES if it is there
        lea list,a2
        move.w games,d3
        bra .next
.look:  move.l (a2)+,a0
        tst.b (a0)
        bne .next
        lea 10(a0),a0
        lea t_games(pc),a1
        bsr same
        beq .found
.next:  dbra d3,.look
        bra show
.found: move.l a2,d0
        sub.l #list+4,d0
        lsr.w #2,d0
        move.w d0,sel
        bra enter

; ---- the list
show:   bsr draw
loop:   bsr frame
        bsr keys                    ; d0: pressed now, or held a while
        lsr.b #1,d0
        bcs up
        lsr.b #1,d0
        bcs down
        lsr.b #1,d0
        bcs pageup
        lsr.b #1,d0
        bcs pagedown
        lsr.b #1,d0
        bcs back                    ; B
        and.b #7,d0                 ; C, A, START
        beq loop
        tst.w games
        beq loop
        bra enter
up:     moveq #-1,d0
        bra move
down:   moveq #1,d0
        bra move
pageup: moveq #-LINES,d0
        bra move
pagedown: moveq #LINES,d0
move:   move.w games,d1
        beq loop
        add.w sel,d0
        bpl .low
        moveq #0,d0
.low:   cmp.w d1,d0
        blt .high
        move.w d1,d0
        subq.w #1,d0
.high:  move.w d0,sel
        bra show

back:   move.w depth,d0
        beq loop
        subq.w #1,d0
        move.w d0,depth
        lsl.w #3,d0
        lea path,a0
        move.l 0(a0,d0.w),dir
        move.l 4(a0,d0.w),-(sp)
        bsr read_dir
        move.l (sp)+,sel            ; and first
        tst.l d0
        bne fail
        bra show

enter:  move.w sel,d0
        lsl.w #2,d0
        lea list,a0
        move.l 0(a0,d0.w),a3
        tst.b (a3)
        bne load
        move.w depth,d0
        cmp.w #16,d0
        beq loop
        addq.w #1,depth
        lsl.w #3,d0
        lea path,a0
        move.l dir,0(a0,d0.w)
        move.l sel,4(a0,d0.w)
        move.l 2(a3),dir
        bsr read_dir
        clr.l sel
        tst.l d0
        bne fail
        bra show

fail:   move.l d0,a0
fatal:  move.l a0,-(sp)
        bsr wipe
        move.l (sp),a0
        moveq #1,d0
        moveq #TOP,d1
        moveq #0,d2
        bsr puts
        move.l (sp)+,a0
        bsr say
        lea t_again(pc),a0
        moveq #1,d0
        moveq #TOP+2,d1
        moveq #0,d2
        bsr puts
.wait:  bsr frame
        bsr keys
        and.b #$f0,d0
        beq .wait
        bsr wipe
        bra again

; Draw all lines
draw:   move.w sel,d0
        move.w first,d1
        cmp.w d1,d0
        bge .below
        move.w d0,d1
.below: move.w d0,d2
        sub.w #LINES-1,d2
        cmp.w d1,d2
        ble .in
        move.w d2,d1
.in:    move.w d1,first
        moveq #0,d5
.line:  lea t_empty(pc),a0
        moveq #0,d2
        move.w first,d3
        add.w d5,d3
        cmp.w games,d3
        bge .put
        cmp.w sel,d3
        bne .plain
        move.w #$2040,d2
.plain: lsl.w #2,d3
        lea list,a0
        move.l 0(a0,d3.w),a0
        tst.b (a0)
        bne .game
        tst.w d2
        bne .game
        move.w #$4000,d2            ; a folder
.game:  lea 10(a0),a0
.put:   moveq #1,d0
        move.w d5,d1
        lsr.w #1,d1
        move.w d1,d3
        add.w d1,d1
        add.w d3,d1                 ; 3 rows for 2 lines
        addq.w #TOP,d1
        btst #0,d5
        beq .front
        add.w #65,d1
.front: bsr puts
        addq.w #1,d5
        cmp.w #LINES,d5
        bne .line
        lea t_help(pc),a0
        tst.w games
        bne .help
        lea t_nogames(pc),a0
.help:  moveq #1,d0
        moveq #26,d1
        move.w #$4000,d2
        bra puts

wipe:   moveq #TOP,d3
.line:  lea t_empty(pc),a0
        moveq #1,d0
        move.w d3,d1
        moveq #0,d2
        bsr puts
        lea t_empty(pc),a0
        moveq #1,d0
        moveq #64,d1
        add.w d3,d1
        bsr puts
        addq.w #1,d3
        cmp.w #27,d3
        bne .line
        rts

; A text a0 at column d0, line d1, in colours d2, to the end of the line
puts:   move.l d3,-(sp)
        lsl.w #6,d1
        add.w d0,d1
        add.w d1,d1
        add.w #PLANE,d1
        bsr vaddr
        moveq #37,d3
        moveq #0,d0
.ch:    move.b (a0)+,d0
        bne .do
        subq.l #1,a0
        moveq #32,d0
.do:    add.w d2,d0
        move.w d0,(a4)
        and.w #$ff,d0
        dbra d3,.ch
        move.l (sp)+,d3
        rts
vaddr:  moveq #0,d0                 ; write to d1 of the video memory
        move.w d1,d0
        lsl.l #2,d0
        lsr.w #2,d0
        swap d0
        or.l #$40000000,d0
        move.l d0,(a5)
        rts

frame:  move.w (a5),d0              ; until the picture is over
        btst #3,d0
        bne frame
.in:    move.w (a5),d0
        btst #3,d0
        beq .in
        rts

keys:   move.b #$40,$a10003         ; START A C B right left down up
        nop
        nop
        move.b $a10003,d0
        and.w #$3f,d0
        move.b #0,$a10003
        nop
        nop
        move.b $a10003,d1
        and.w #$30,d1
        lsl.w #2,d1
        or.w d1,d0
        not.b d0
        move.w pad,d1
        move.w d0,pad
        cmp.w d0,d1
        bne .new
        addq.w #1,held
        cmp.w #20,held
        blt .no
        subq.w #4,held
        and.w #$0f,d0               ; only the cross repeats
        rts
.no:    moveq #0,d0
        rts
.new:   clr.w held
        not.w d1
        and.w d1,d0
        rts

; Over serial, with a new line: for tests
say:    bsr sayb
        moveq #13,d0
        bsr sayc
        moveq #10,d0
sayc:   btst #2,CTRL+1(a6)
        bne sayc
        move.w d0,SAY(a6)
        nop
        rts
sayb:   moveq #0,d0
        move.b (a0)+,d0
        beq .end
        bsr sayc
        bra sayb
.end:   rts
sayhex: move.l d2,-(sp)             ; d0
        move.l d0,d1
        moveq #7,d2
.dig:   rol.l #4,d1
        moveq #15,d0
        and.w d1,d0
        cmp.w #10,d0
        blt .num
        addq.w #7,d0
.num:   add.w #48,d0
        bsr sayc
        dbra d2,.dig
        move.l (sp)+,d2
        rts

; ---- the card
spi:    move.w d0,(a6)              ; a byte d0 there, another back
.wait:  btst #0,CTRL+1(a6)
        bne .wait
        move.w (a6),d0
        rts

; Command d0 with d1, sum d2: the answer in d0
command: movem.l d1/d3,-(sp)
        move.w d0,d3
        moveq #-1,d0
        bsr spi
        move.w d3,d0
        or.w #$40,d0
        bsr spi
        moveq #3,d3
.arg:   rol.l #8,d1
        move.b d1,d0
        bsr spi
        dbra d3,.arg
        move.w d2,d0
        bsr spi
        moveq #20,d3
.wait:  moveq #-1,d0
        bsr spi
        tst.b d0
        bpl .got
        dbra d3,.wait
.got:   movem.l (sp)+,d1/d3
        tst.b d0
        rts

; Ready the card: d0 = 0, or a text
card:   move.w #0,CTRL(a6)          ; slow, not selected
        moveq #15,d3
.clocks: moveq #-1,d0
        bsr spi
        dbra d3,.clocks
        move.w #1,CTRL(a6)
        moveq #20,d3
.reset: moveq #0,d0
        moveq #0,d1
        move.w #$95,d2
        bsr command
        cmp.b #1,d0
        beq .there
        dbra d3,.reset
        move.l #t_nocard,d0
        rts
.there: moveq #8,d0                 ; a card of version 2 knows this
        move.l #$1aa,d1
        move.w #$87,d2
        bsr command
        moveq #0,d4
        btst #2,d0
        bne .old
        move.l #$40000000,d4
        moveq #3,d3
.rest:  moveq #-1,d0
        bsr spi
        dbra d3,.rest
.old:   move.w #4000,d3             ; it may take a second
.wake:  moveq #55,d0
        moveq #0,d1
        move.w #$ff,d2
        bsr command
        moveq #41,d0
        move.l d4,d1
        bsr command
        beq .awake
        dbra d3,.wake
        move.l #t_asleep,d0
        rts
.awake: st bytes
        tst.l d4
        beq .size
        moveq #58,d0
        moveq #0,d1
        bsr command
        moveq #-1,d0
        bsr spi
        btst #6,d0
        bne .blocks
        bra .more
.blocks: clr.w bytes
.more:  moveq #2,d3
.r2:    moveq #-1,d0
        bsr spi
        dbra d3,.r2
.size:  moveq #16,d0
        move.l #512,d1
        move.w #$ff,d2
        bsr command
        move.w #3,CTRL(a6)          ; quick from now on
        moveq #0,d0
        rts

; Block d0 to the place set with setdest or after the last one. d0: 0, or a text
block:  movem.l d3-d4,-(sp)
        move.l d0,d4
        moveq #4,d3
.try:   move.l d4,d1
        tst.w bytes
        beq .go
        lsl.l #8,d1
        add.l d1,d1
.go:    moveq #17,d0
        move.w #$ff,d2
        bsr command
        bne .bad
        move.w d0,BLOCK(a6)
.wait:  btst #0,CTRL+1(a6)
        bne .wait
        btst #1,CTRL+1(a6)
        beq .good
        ; what came is thrown away: back to where it began
.bad:   moveq #-1,d0
        bsr spi
        move.l dest,d0
        bsr setdest
        dbra d3,.try
        move.l #t_read,d0
        bra .end
.good:  add.l #512,dest
        moveq #0,d0
.end:   movem.l (sp)+,d3-d4
        rts
setdest: move.l d0,dest
        swap d0
        move.w d0,DEST(a6)
        swap d0
        move.w d0,DEST+2(a6)
        rts
; Block d0 into buf
bufblock: move.l d0,-(sp)
        move.l #buf-$ff0000+$7e0000,d0
        bsr setdest
        move.l (sp)+,d0
        bra block

le32:   move.b 3(a0),d0             ; the card's numbers are the other way round
        lsl.w #8,d0
        move.b 2(a0),d0
        swap d0
le16:   move.b 1(a0),d0
        lsl.w #8,d0
        move.b (a0),d0
        rts

; Find the file system: d0 = 0, or a text
mount:  moveq #-1,d0
        move.l d0,fatat
        bsr card
        tst.l d0
        bne .ret
        moveq #0,d3                 ; where the partition begins
        moveq #0,d0
        bsr bufblock
        tst.l d0
        bne .ret
        bsr isfat
        beq .fat
        lea buf+$1c6,a0
        bsr le32
        move.l d0,d3
        beq .not
        bsr bufblock
        tst.l d0
        bne .ret
        bsr isfat
        beq .fat
.not:   move.l #t_nofat,d0
.ret:   rts
.fat:   moveq #0,d0
        lea buf+14,a0
        bsr le16
        add.l d0,d3
        move.l d3,fat0
        lea buf+36,a0
        bsr le32
        moveq #0,d1
        move.b buf+16,d1            ; so many tables
.tables: add.l d0,d3
        subq.w #1,d1
        bne .tables
        move.l d3,data0
        moveq #0,d0
        move.b buf+13,d0
        beq .not
        moveq #-1,d1
.pow:   addq.w #1,d1
        lsr.w #1,d0
        bne .pow
        move.w d1,shift
        lea buf+44,a0
        bsr le32
        move.l d0,dir
        moveq #0,d0
        rts
isfat:  cmp.w #$55aa,buf+510
        bne .no
        cmp.l #$46415433,buf+82     ; FAT32
        bne .no
        tst.b buf+11                ; blocks of 512
        bne .no
        cmp.b #2,buf+12
.no:    rts

; The first block of cluster d0, in d0
where:  subq.l #2,d0
        move.w shift,d1
        lsl.l d1,d0
        add.l data0,d0
        rts
; The cluster after d0, in d0; less than 2: none. A card fault ends the file
after:  move.l d0,-(sp)
        lsr.l #7,d0
        add.l fat0,d0
        cmp.l fatat,d0
        beq .have
        move.l d0,fatat
        move.l dest,-(sp)
        move.l d0,-(sp)
        move.l #fatbuf-$ff0000+$7e0000,d0
        bsr setdest
        move.l (sp)+,d0
        bsr block
        move.l d0,d1
        move.l (sp)+,d0
        move.l d1,-(sp)
        bsr setdest
        move.l (sp)+,d1
        beq .have
        addq.l #4,sp
        moveq #-1,d0
        move.l d0,fatat
        moveq #0,d0
        rts
.have:  move.l (sp)+,d0
        and.w #127,d0
        lsl.w #2,d0
        lea fatbuf,a0
        add.w d0,a0
        bsr le32
        and.l #$fffffff,d0
        cmp.l #$ffffff7,d0
        blo .ok
        moveq #0,d0
.ok:    rts

; ---- a folder: dir into pool and list. d0 = 0, or a text. Changes all
read_dir: move.l #pool,free
        clr.w count
        clr.w games
        clr.w haslong
        move.l dir,d7
.cluster: move.l d7,d0
        bsr where
        move.l d0,d6
        moveq #1,d5
        move.w shift,d1
        lsl.w d1,d5
.block: move.l d6,d0
        bsr bufblock
        tst.l d0
        bne .ret
        lea buf,a2
        moveq #15,d4
.entry: move.b (a2),d0
        beq .done                   ; no more
        bsr entry
        lea 32(a2),a2
        dbra d4,.entry
        addq.l #1,d6
        subq.w #1,d5
        bne .block
        move.l d7,d0
        bsr after
        move.l d0,d7
        cmp.l #2,d0
        bhs .cluster
.done:  moveq #0,d0
.ret:   rts

; One of the folder's entries, a2. Keeps d4-d7/a2
entry:  cmp.b #$e5,d0
        beq .forget
        move.b 11(a2),d1
        and.b #$3f,d1
        cmp.b #$0f,d1
        bne .real
        ; a part of a long name: 13 letters
        move.b d0,d1
        and.w #$1f,d1
        beq .forget
        subq.w #1,d1
        mulu #13,d1
        cmp.w #247,d1
        bhi .forget
        lea lname,a0
        add.w d1,a0
        btst #6,d0
        beq .part
        clr.b 13(a0)
        move.w #1,haslong
.part:  lea t_where(pc),a1
        moveq #12,d3
.ch:    moveq #0,d0
        move.b (a1)+,d0
        move.b 1(a2,d0.w),d1        ; the upper half
        move.b 0(a2,d0.w),d0
        tst.b d1
        beq .latin
        moveq #'?',d0
        cmp.b #$ff,d1               ; after its end
        bne .latin
        moveq #0,d0
.latin: move.b d0,(a0)+
        dbra d3,.ch
        rts
.forget: clr.w haslong
        rts
.real:  and.b #$0c,d1               ; the card's own name, and what belongs to the system
        bne .forget
        tst.w haslong
        bne .named
        ; the short name: 8 letters, a dot, 3
        lea lname,a0
        move.l a2,a1
        moveq #7,d3
        bsr .copy
        cmp.b #32,8(a2)
        beq .noext
        move.b #'.',(a0)+
        lea 8(a2),a1
        moveq #2,d3
        bsr .copy
.noext: clr.b (a0)
.named: clr.w haslong
        ; in capitals; a1: its last dot
        lea lname,a0
        cmp.b #'.',(a0)
        beq .ret
        sub.l a1,a1
.caps:  move.b (a0)+,d0
        beq .capped
        cmp.b #'.',d0
        bne .nodot
        lea -1(a0),a1
.nodot: cmp.b #'a',d0
        blo .fine
        cmp.b #'z',d0
        bhi .odd
        sub.b #32,d0
        bra .put
.fine:  cmp.b #32,d0
        bhs .put
.odd:   moveq #'?',d0
.put:   move.b d0,-1(a0)
        bra .caps
.capped: moveq #0,d3                ; its kind: 0 a folder, 1 a game, 2 a save
        btst #4,11(a2)
        bne .keep
        cmp.w #0,a1
        beq .ret
        move.b 1(a1),d0
        lsl.w #8,d0
        move.b 2(a1),d0
        swap d0
        move.b 3(a1),d0
        lsl.w #8,d0
        tst.b 3(a1)
        beq .two
        move.b 4(a1),d0
.two:   moveq #1,d3
        cmp.l #$4d440000,d0         ; MD
        beq .cut
        cmp.l #$47454e00,d0         ; GEN
        beq .cut
        cmp.l #$42494e00,d0         ; BIN
        beq .cut
        moveq #2,d3
        cmp.l #$53524d00,d0         ; SRM
        bne .ret
.cut:   clr.b (a1)
.keep:  cmp.w #ENTRIES,count
        bhs .ret
        move.l free,a1
        cmp.l #pool+$a000-270,a1
        bhs .ret
        move.l a1,a3
        move.b d3,(a1)+
        clr.b (a1)+
        lea 20(a2),a0
        bsr le16
        swap d0
        lea 26(a2),a0
        bsr le16
        and.l #$fffffff,d0
        move.l d0,(a1)+
        lea 28(a2),a0
        bsr le32
        move.l d0,(a1)+
        lea lname,a0
.name:  move.b (a0)+,(a1)+
        bne .name
        move.l a1,d0
        addq.l #1,d0
        and.w #$fffe,d0
        move.l d0,free
        ; its place in the list: halve what is left
        movem.l d4-d5/a2,-(sp)
        lea list,a2
        moveq #0,d4
        move.w count,d5
.half:  cmp.w d4,d5
        beq .place
        move.w d4,d0
        add.w d5,d0
        lsr.w #1,d0
        move.w d0,d1
        lsl.w #2,d1
        move.l 0(a2,d1.w),a0
        move.l a3,a1
        bsr order                   ; the one there, and ours
        bhi .lower
        move.w d0,d4
        addq.w #1,d4
        bra .half
.lower: move.w d0,d5
        bra .half
.place: move.w count,d0
        move.w d0,d1
        sub.w d4,d1
        lsl.w #2,d0
        lea 0(a2,d0.w),a0
        lea 4(a0),a1
        bra .m
.move:  move.l -(a0),-(a1)
.m:     dbra d1,.move
        move.l a3,(a0)
        addq.w #1,count
        cmp.b #2,(a3)
        beq .nogame
        addq.w #1,games
.nogame: movem.l (sp)+,d4-d5/a2
.ret:   rts
.copy:  move.b (a1)+,d0             ; d3 + 1 letters without the spaces
        cmp.b #32,d0
        beq .skip
        move.b d0,(a0)+
.skip:  dbra d3,.copy
        rts

; Flags as of entry a0 - entry a1: kind, then name. Only a0, a1 and d2 change
order:  move.b (a0),d2
        cmp.b (a1),d2
        bne differ
        lea 10(a0),a0
        lea 10(a1),a1
same:   move.b (a0)+,d2             ; two texts
        cmp.b (a1)+,d2
        bne differ
        tst.b d2
        bne same
differ: rts

; ---- a game: entry a3
load:   bsr wipe
        lea 10(a3),a0
        moveq #1,d0
        moveq #TOP,d1
        moveq #0,d2
        bsr puts
        lea 10(a3),a0
        bsr say
        move.l 6(a3),d0
        cmp.l #512,d0
        blo .odd
        cmp.l #$7e0000,d0
        bls .fits
.odd:   move.l #t_big,d0
        bra fail
.fits:  bsr sayhex
        moveq #0,d0
        bsr setdest
        bsr file
        tst.l d0
        bne fail
        ; the rest of the first 4 MB as an empty cartridge has it
        move.l 6(a3),d1
        addq.l #1,d1
        and.w #$fffe,d1
        moveq #-1,d0
        lea SHOW,a0
        add.l d1,a0
.one:   cmp.l #SHOW+$400000,a0
        bhs .filled
        move.w a0,d1
        and.w #63,d1
        beq .fast
        move.w d0,(a0)+
        bra .one
.fast:  moveq #-1,d1
        move.l d1,d2
        move.l d1,d3
        move.l d1,d4
        move.l d1,d5
        move.l d1,d6
        move.l d1,d7
        move.l d1,a1
.lines: movem.l d0-d6/a1,(a0)
        movem.l d0-d6/a1,32(a0)
        lea 64(a0),a0
        cmp.l #SHOW+$400000,a0
        blo .lines
.filled:
        ; battery memory: as new, or what was saved
        lea SAVES,a0
        move.w #$3fff,d1
.new:   move.l d0,(a0)+
        dbra d1,.new
        move.l a3,a2
        moveq #0,d3
        move.w games,d3
        move.w count,d4
        sub.w d3,d4
        lsl.w #2,d3
        lea list,a1
        add.w d3,a1
        bra .nexts
.saves: move.l (a1)+,a3
        move.l a1,-(sp)
        lea 10(a3),a0
        lea 10(a2),a1
        bsr same
        beq .saved
        move.l (sp)+,a1
.nexts: dbra d4,.saves
        bra .nosave
.saved: addq.l #4,sp
        cmp.l #$10000,6(a3)
        bhi .nosave
        move.l #$7f0000,d0
        bsr setdest
        move.l a2,-(sp)
        bsr file
        move.l (sp)+,a2
        tst.l d0
        bne fail
        lea t_saved(pc),a0
        bsr say
.nosave: move.l 6(a2),d7
        bra cartridge

; Read the file of entry a3 to where dest is. d0 = 0, or a text. Keeps a3
file:   move.l 6(a3),d6
        add.l #511,d6
        lsr.l #8,d6
        lsr.l #1,d6                 ; blocks
        move.l d6,d3
        beq .good
        move.l 2(a3),d7
.cluster: cmp.l #2,d7
        blo .cut
        move.l d7,d0
        bsr where
        move.l d0,d4
        moveq #1,d5
        move.w shift,d1
        lsl.w d1,d5
.block: move.l d4,d0
        bsr block
        tst.l d0
        bne .ret
        subq.l #1,d6
        beq .good
        move.w d6,d0
        and.w #63,d0
        bne .nobar
        bsr bar
.nobar: addq.l #1,d4
        subq.w #1,d5
        bne .block
        move.l d7,d0
        bsr after
        move.l d0,d7
        bra .cluster
.cut:   move.l #t_read,d0
.ret:   rts
.good:  moveq #0,d0
        rts
; A line that grows: d6 blocks to go of d3
bar:    move.l d3,d0
        sub.l d6,d0
        mulu #38,d0                 ; up to 16384 blocks
        divu d3,d0
        move.w d0,d2
        move.w #(TOP+2)*128+2+PLANE,d1
        bsr vaddr
.on:    move.w #$2060,(a4)
        dbra d2,.on
        rts

; ---- What the cartridge has: the rules of md-touch4's md.c. d7: the ROM's size
cartridge: lea SHOW,a2
        moveq #0,d4                 ; flags: PAL 80, abroad 40, big 20, saves 10, from the start 08, serial memory 04
        cmp.l #$400000,d7
        bls .small
        or.w #$20,d4
.small: moveq #0,d3                 ; regions: 1 Japan, 4 USA, 8 Europe
        lea $1f0(a2),a0
        move.b (a0),d0
        cmp.b #'E',d0               ; a letter first
        beq .letters
        sub.b #48,d0
        bcs .letters
        cmp.b #10,d0
        blo .digit
        subq.b #7,d0
        cmp.b #10,d0
        blo .letters
        cmp.b #15,d0
        bhi .letters
.digit: and.w #$0f,d0
        move.w d0,d3
.letters: moveq #2,d1
.letter: move.b (a0)+,d0
        cmp.b #'J',d0
        bne .notj
        or.w #1,d3
.notj:  cmp.b #'U',d0
        bne .notu
        or.w #4,d3
.notu:  cmp.b #'E',d0
        bne .note
        or.w #8,d3
.note:  dbra d1,.letter
        btst #2,d3
        bne .abroad
        btst #0,d3
        bne .japan
        btst #3,d3
        beq .abroad
        or.w #$80,d4
.abroad: or.w #$40,d4
.japan:
        ; saves: from d5 to d6
        moveq #1,d5
        moveq #0,d6
        moveq #0,d3                 ; serial memory's wires
        lea $183(a2),a0
        move.w #$1b0,d2
        cmp.w #$5241,0(a2,d2.w)     ; RA
        bne .nora
        move.l $1b4(a2),d0
        move.l $1b8(a2),d1
        cmp.l #$200000,d0
        blo .sig
        cmp.l #$400000,d1
        bhs .sig
        cmp.l d0,d1
        blo .sig
        move.l d1,d2
        sub.l d0,d2
        cmp.l #$10000,d2
        bhs .sig
        move.l d0,d5
        and.w #$fffe,d5
        move.l d1,d6
        or.w #1,d6
.sig:   cmp.b #$e8,$1b2(a2)
        bne .nora
        move.l #$00fe3100,d3        ; as Sega did it
.nora:  moveq #10,d1                ; the serial number, without spaces before it
.space: cmp.b #32,(a0)
        bne .number
        addq.l #1,a0
        dbra d1,.space
.number: lea t_wires(pc),a1
.wire:  move.l (a1)+,d0
        beq .nowire
        move.l a0,-(sp)
        move.l a1,-(sp)
.cmp:   move.b (a1)+,d1
        beq .hit
        cmp.b (a0)+,d1
        beq .cmp
        move.l (sp)+,a1
        move.l (sp)+,a0
        lea 10(a1),a1
        bra .wire
.hit:   addq.l #4,sp
        move.l (sp)+,a0
        moveq #1,d1
        cmp.l d1,d0                 ; not wires: Buck Rogers does not tell of its saves
        bne .wired
        move.l #$200000,d5
        move.l #$203fff,d6
        bra .nowire
.wired: move.l d0,d3
.nowire: tst.l d3
        beq .noserial
        or.w #4,d4
        bra .write
.noserial: cmp.l d6,d5
        bhs .write
        or.w #$10,d4
        cmp.l d5,d7
        bhi .write
        or.w #8,d4
.write: lea conf,a0
        clr.b (a0)+
        move.b d4,(a0)+
        lsl.l #8,d5
        move.l d5,(a0)              ; three bytes, then three
        lsl.l #8,d6
        rol.l #8,d6                 ; upper byte lowest
        move.b d6,3(a0)
        rol.l #8,d6
        move.b d6,4(a0)
        rol.l #8,d6
        move.b d6,5(a0)
        move.l d3,6(a0)
        lea conf,a0
        moveq #5,d1
.shift: move.w (a0),d0
        move.w (a0)+,CART(a6)
        dbra d1,.shift
        lea conf,a0
        move.l (a0)+,d0
        bsr sayhex
        move.l (a0)+,d0
        bsr sayhex
        move.l (a0)+,d0
        bsr sayhex
        lea t_go(pc),a0
        bsr say
        ; the work RAM as after switching on
        moveq #0,d0
        lea $ff0000,a0
        move.w #$3fff,d1
.ram:   move.l d0,(a0)+
        dbra d1,.ram
        move.w d0,GO(a6)
.end:   bra .end

; ---- tables
t_regs: dc.w $8004,$8114,$8200+PLANE/$400,$833c,$8407,$8578,$8600,$8702,$8800,$8900
        dc.w $8aff,$8b00,$8c81,$8d3f,$8e00,$8f02,$9001,$9100,$9200
t_pal:  dc.w $0000,$0eee,$0420,0,0,0,0,0,0,0,0,0,0,0,0,0    ; a line of the list
        dc.w $0000,$0200,$0eee,0,0,0,0,0,0,0,0,0,0,0,0,0    ; the one chosen
        dc.w $0000,$00ce,$0420,0,0,0,0,0,0,0,0,0,0,0,0,0    ; titles and folders
t_where: dc.b 1,3,5,7,9,14,16,18,20,22,24,28,30             ; letters of a long name in an entry
t_name: dc.b "MD-TANG-HD",0
t_start: dc.b "MENU",0
t_games: dc.b "GAMES",0
t_help: dc.b "A OR START: PLAY   B: BACK",0
t_nogames: dc.b "NO GAMES HERE   B: BACK",0
t_empty: dc.b 0
t_again: dc.b "PRESS A TO TRY AGAIN",0
t_oops: dc.b "THE MENU HAS A FAULT",0
t_nocard: dc.b "NO SD CARD",0
t_asleep: dc.b "THE SD CARD DOES NOT START",0
t_nofat: dc.b "THE SD CARD IS NOT FAT32",0
t_read: dc.b "CANNOT READ THE SD CARD",0
t_big:  dc.b "NOT A GAME, OR TOO BIG",0
t_saved: dc.b "WITH SAVE",0
t_go:   dc.b " GO",0
        even
t_wires:
