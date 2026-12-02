;=============================================================================
; AB-Consult - RefDes Tune Tool (Cadence PCB Editor 23.1)
; Automates post-placement cleanup of Assembly Reference Designators
; (REF DES/ASSEMBLY_TOP and REF DES/ASSEMBLY_BOTTOM) relative to component
; Assembly Outlines (PACKAGE GEOMETRY/ASSEMBLY_TOP and _BOTTOM).
;
; Features:
;   - Rotate Text ("longest_side" orthogonal or "sym_angle" non-orthogonal)
;   - Center Text (visual baseline-compensated centering + Dx/Dy/Offset corr)
;   - Fit Text (largest fitting ASM_AUTO_* text block in ID range with clearance)
;   - Mirroring Policy ("bottom" or "none")
;   - Side Filter ("both", "top", "bottom")
;   - Interactive mode with docked Options panel (axlMiniStatusLoad),
;     single-click, drag-box, Apply to All, and per-action Undo/Oops
;   - Headless API (abcRefdesTuneRun) and CLI batch mode (abc_refdes_tune batch)
;   - [refdes_tune] settings persistence in board "ABC_SETTINGS" attachment
;   - Never auto-saves .brd
;=============================================================================

_abcRdtSettingsSection = "refdes_tune"
_abcRdtPi = 3.141592653589793
_abcRdtDegToRad = 3.141592653589793 / 180.0
_abcRdtSquareTolMm = 0.01
_abcRdtCloseTolMm = 0.01

; Interactive session globals
_abcRdtNotDone = nil
_abcRdtTxnMark = nil
_abcRdtActiveForm = nil
_abcRdtFormSym = nil
_abcRdtSavedCfgThisSession = nil
_abcRdtAutoSetupArgsThisSession = nil
_abcRdtFormName = symbolToString(gensym('abc_refdes_tune_opts_))

;-----------------------------------------------------------------------------
; Inline Options Side Panel Definition (axlMiniStatusLoad / finline.il rules)
;   - Every non-blank line must contain a tab character
;   - Escape double quotes with \"
;   - Avoid unescaped parentheses ()
;-----------------------------------------------------------------------------

_abcRdtOptionsFormDefn = '("
	FILE_TYPE=FORM_DEFN VERSION=2
	FORM
	FIXED
	PORT 30 55
	HEADER \"RefDes Tune\"

	POPUP <RDT_SIDE_POP>\"Both\"\"both\",\"Top\"\"top\",\"Bottom\"\"bottom\".
	POPUP <RDT_HORIZ_POP>\"0\"\"0\",\"180\"\"180\".
	POPUP <RDT_VERT_POP>\"90\"\"90\",\"270\"\"270\".

	TILE

	GROUP \"Mode\"
	GLOC 1 0
	GSIZE 28 11
	ENDGROUP

	FIELD opt_rotate
	FLOC 3 2
	CHECKLIST \"Rotate Text\"
	ENDFIELD

	FIELD opt_center
	FLOC 3 4
	CHECKLIST \"Center Text\"
	ENDFIELD

	TEXT \"Dx mm:\"
	FLOC 5 6
	ENDTEXT

	FIELD dx_mm
	FLOC 11 6
	STRFILLIN 5 16
	ENDFIELD

	TEXT \"Dy:\"
	FLOC 18 6
	ENDTEXT

	FIELD dy_mm
	FLOC 22 6
	STRFILLIN 5 16
	ENDFIELD

	FIELD opt_fit
	FLOC 3 8
	CHECKLIST \"Fit Text\"
	ENDFIELD

	GROUP \"Rotation\"
	GLOC 1 12
	GSIZE 28 11
	ENDGROUP

	FIELD rot_sym
	FLOC 3 14
	CHECKLIST \"Follow angle\" \"rdt_rot_grp\"
	ENDFIELD

	FIELD rot_longest
	FLOC 3 16
	CHECKLIST \"Longest side\" \"rdt_rot_grp\"
	ENDFIELD

	TEXT \"Top H:\"
	FLOC 3 18
	ENDTEXT

	FIELD top_horiz_deg
	FLOC 10 18
	ENUMSET 5
	POP \"RDT_HORIZ_POP\"
	ENDFIELD

	TEXT \"Top V:\"
	FLOC 17 18
	ENDTEXT

	FIELD top_vert_deg
	FLOC 23 18
	ENUMSET 4
	POP \"RDT_VERT_POP\"
	ENDFIELD

	TEXT \"Bot H:\"
	FLOC 3 20
	ENDTEXT

	FIELD bot_horiz_deg
	FLOC 10 20
	ENUMSET 5
	POP \"RDT_HORIZ_POP\"
	ENDFIELD

	TEXT \"Bot V:\"
	FLOC 17 20
	ENDTEXT

	FIELD bot_vert_deg
	FLOC 23 20
	ENUMSET 4
	POP \"RDT_VERT_POP\"
	ENDFIELD

	GROUP \"Center / Fit\"
	GLOC 1 24
	GSIZE 28 14
	ENDGROUP

	TEXT \"Offset mm:\"
	FLOC 3 26
	ENDTEXT

	FIELD offset_corr_mm
	FLOC 16 26
	STRFILLIN 11 16
	ENDFIELD

	TEXT \"Prefix:\"
	FLOC 3 28
	ENDTEXT

	FIELD tb_prefix
	FLOC 16 28
	STRFILLIN 11 64
	ENDFIELD

	TEXT \"ID min:\"
	FLOC 3 30
	ENDTEXT

	FIELD tb_min_id
	FLOC 10 30
	STRFILLIN 5 8
	ENDFIELD

	TEXT \"max:\"
	FLOC 17 30
	ENDTEXT

	FIELD tb_max_id
	FLOC 22 30
	STRFILLIN 5 8
	ENDFIELD

	FIELD auto_setup_btn
	FLOC 3 32
	MENUBUTTON \"Auto Setup\" 24 3
	ENDFIELD

	TEXT \"Margin %:\"
	FLOC 3 36
	ENDTEXT

	FIELD margin_pct
	FLOC 16 36
	STRFILLIN 11 16
	ENDFIELD

	GROUP \"Batch\"
	GLOC 1 39
	GSIZE 28 10
	ENDGROUP

	TEXT \"Side:\"
	FLOC 3 41
	ENDTEXT

	FIELD side_filter
	FLOC 16 41
	ENUMSET 10
	POP \"RDT_SIDE_POP\"
	ENDFIELD

	FIELD opt_highlight
	FLOC 3 43
	CHECKLIST \"Highlight skipped / verify\"
	ENDFIELD

	FIELD apply_all_btn
	FLOC 3 45
	MENUBUTTON \"Apply to All\" 24 3
	ENDFIELD

	FIELD save_btn
	FLOC 1 50
	MENUBUTTON \"Save\" 13 3
	ENDFIELD

	FIELD done_btn
	FLOC 16 50
	MENUBUTTON \"Done\" 13 3
	ENDFIELD

	ENDTILE
	ENDFORM
")

;-----------------------------------------------------------------------------
; Default Settings & Persistence ([refdes_tune] in ABC_SETTINGS)
;-----------------------------------------------------------------------------

procedure( _abcRdtDefaultSettings()
  list(nil
    'sideFilter    "both"
    'rotate        t
    'center        t
    'fit           t
    'dxMm          0.0
    'dyMm          0.0
    'rotMode       "sym_angle"
    'topHorizDeg   0
    'topVertDeg    90
    'botHorizDeg   0
    'botVertDeg    270
    'offsetCorrMm  0.0
    'tbPrefix        "ASM_AUTO_"
    'tbMinId         10
    'tbMaxId         16
    'marginPct       15.0
    'highlightIssues t
  )
)

procedure( _abcRdtNormalizeSideFilter(val)
  let( (s)
    s = lowerCase(_abcTrim(val))
    if( member(s '("both" "top" "bottom")) then s else nil )
  )
)

procedure( _abcRdtNormalizeRotMode(val)
  let( (s)
    s = lowerCase(_abcTrim(val))
    if( member(s '("longest_side" "sym_angle")) then s else nil )
  )
)

procedure( _abcRdtNormalizeHorizDeg(val)
  let( (f i)
    f = _abcParseFloat(val)
    if( numberp(f) then
      i = round(f)
      if( abs(f - float(i)) < 0.001 && member(i '(0 180)) then i else nil )
    else
      nil
    )
  )
)

procedure( _abcRdtNormalizeVertDeg(val)
  let( (f i)
    f = _abcParseFloat(val)
    if( numberp(f) then
      i = round(f)
      if( abs(f - float(i)) < 0.001 && member(i '(90 270)) then i else nil )
    else
      nil
    )
  )
)

procedure( _abcRdtLoadSavedSettings()
  let( (sec def side rotMode th tv bh bv minId maxId mgn)
    sec = _abcRdtSettingsSection
    def = _abcRdtDefaultSettings()

    side = _abcRdtNormalizeSideFilter(_abcGetSetting(sec "side_filter" def->sideFilter))
    unless( side side = def->sideFilter )

    rotMode = _abcRdtNormalizeRotMode(_abcGetSetting(sec "rot_mode" def->rotMode))
    unless( rotMode rotMode = def->rotMode )

    th = _abcRdtNormalizeHorizDeg(_abcGetIntSetting(sec "top_horiz_deg" def->topHorizDeg))
    unless( fixp(th) th = def->topHorizDeg )

    tv = _abcRdtNormalizeVertDeg(_abcGetIntSetting(sec "top_vert_deg" def->topVertDeg))
    unless( fixp(tv) tv = def->topVertDeg )

    bh = _abcRdtNormalizeHorizDeg(_abcGetIntSetting(sec "bot_horiz_deg" def->botHorizDeg))
    unless( fixp(bh) bh = def->botHorizDeg )

    bv = _abcRdtNormalizeVertDeg(_abcGetIntSetting(sec "bot_vert_deg" def->botVertDeg))
    unless( fixp(bv) bv = def->botVertDeg )

    minId = _abcGetIntSetting(sec "tb_min_id" def->tbMinId)
    maxId = _abcGetIntSetting(sec "tb_max_id" def->tbMaxId)
    when( !fixp(minId) || minId < 1 minId = def->tbMinId )
    when( !fixp(maxId) || maxId < minId maxId = max(minId def->tbMaxId) )

    mgn = _abcGetFloatSetting(sec "margin_pct" def->marginPct)
    when( !numberp(mgn) || mgn < 0.0 || mgn > 45.0 mgn = def->marginPct )

    list(nil
      'sideFilter    side
      'rotate        _abcGetBoolSetting(sec "rotate" def->rotate)
      'center        _abcGetBoolSetting(sec "center" def->center)
      'fit           _abcGetBoolSetting(sec "fit" def->fit)
      'dxMm          _abcGetFloatSetting(sec "dx_mm" def->dxMm)
      'dyMm          _abcGetFloatSetting(sec "dy_mm" def->dyMm)
      'rotMode       rotMode
      'topHorizDeg   th
      'topVertDeg    tv
      'botHorizDeg   bh
      'botVertDeg    bv
      'offsetCorrMm  _abcGetFloatSetting(sec "offset_corr_mm" def->offsetCorrMm)
      'tbPrefix      (if _abcHasSetting(sec "tb_prefix") then
                        _abcTrim(_abcGetSetting(sec "tb_prefix" ""))
                      else
                        def->tbPrefix)
      'tbMinId         minId
      'tbMaxId         maxId
      'marginPct       mgn
      'highlightIssues _abcGetBoolSetting(sec "highlight_issues" def->highlightIssues)
    )
  )
)

procedure( _abcRdtSaveSettings(cfg)
  _abcSetSectionSettings(
    _abcRdtSettingsSection
    list(
      list("side_filter"      cfg->sideFilter)
      list("rotate"           cfg->rotate)
      list("center"           cfg->center)
      list("fit"              cfg->fit)
      list("dx_mm"            sprintf(nil "%.4f" float(cfg->dxMm)))
      list("dy_mm"            sprintf(nil "%.4f" float(cfg->dyMm)))
      list("rot_mode"         cfg->rotMode)
      list("top_horiz_deg"    cfg->topHorizDeg)
      list("top_vert_deg"     cfg->topVertDeg)
      list("bot_horiz_deg"    cfg->botHorizDeg)
      list("bot_vert_deg"     cfg->botVertDeg)
      list("offset_corr_mm"   sprintf(nil "%.4f" float(cfg->offsetCorrMm)))
      list("tb_prefix"        cfg->tbPrefix)
      list("tb_min_id"        cfg->tbMinId)
      list("tb_max_id"        cfg->tbMaxId)
      list("margin_pct"       sprintf(nil "%.2f" float(cfg->marginPct)))
      list("highlight_issues" cfg->highlightIssues)
    )
  )
)

;-----------------------------------------------------------------------------
; Geometry, Angle, and Oriented Bounding Box Helpers
;-----------------------------------------------------------------------------

procedure( _abcRdtNormAngle360(deg)
  let( (r)
    r = if( numberp(deg) then float(deg) else 0.0 )
    while( r < 0.0
      r = r + 360.0
    )
    while( r >= 360.0
      r = r - 360.0
    )
    when( r > 359.9999 || r < 0.0001
      r = 0.0
    )
    r
  )
)

procedure( _abcRdtNormAngle180(deg)
  let( (r)
    r = if( numberp(deg) then float(deg) else 0.0 )
    while( r < 0.0
      r = r + 180.0
    )
    while( r >= 180.0
      r = r - 180.0
    )
    when( r > 179.9999 || r < 0.0001
      r = 0.0
    )
    r
  )
)

procedure( _abcRdtNormRad2Pi(rad)
  let( (r twoPi)
    twoPi = 2.0 * _abcRdtPi
    r = float(rad)
    while( r < 0.0
      r = r + twoPi
    )
    while( r >= twoPi
      r = r - twoPi
    )
    r
  )
)

procedure( _abcRdtAngleOnArcP(angRad startRad endRad isCw)
  let( (a a1 a2 span delta eps)
    eps = 0.000001
    a  = _abcRdtNormRad2Pi(angRad)
    a1 = _abcRdtNormRad2Pi(startRad)
    a2 = _abcRdtNormRad2Pi(endRad)
    if( isCw then
      span  = _abcRdtNormRad2Pi(a1 - a2)
      delta = _abcRdtNormRad2Pi(a1 - a)
    else
      span  = _abcRdtNormRad2Pi(a2 - a1)
      delta = _abcRdtNormRad2Pi(a - a1)
    )
    delta <= (span + eps)
  )
)

procedure( _abcRdtBBoxCenter(bBox)
  let( (ll ur)
    if( bBox && listp(bBox) && listp(car(bBox)) && listp(cadr(bBox)) then
      ll = car(bBox)
      ur = cadr(bBox)
      if( numberp(car(ll)) && numberp(cadr(ll)) && numberp(car(ur)) && numberp(cadr(ur)) then
        list((float(car(ll)) + float(car(ur))) / 2.0
             (float(cadr(ll)) + float(cadr(ur))) / 2.0)
      else
        nil
      )
    else
      nil
    )
  )
)

procedure( _abcRdtExtendLocalBounds(bounds lx ly)
  if( null(bounds) then
    list(lx lx ly ly)
  else
    list(
      min(car(bounds) lx)
      max(cadr(bounds) lx)
      min(caddr(bounds) ly)
      max(cadddr(bounds) ly)
    )
  )
)

procedure( _abcRdtBoardToLocal(pt ox oy cosN sinN)
  let( (dx dy)
    dx = float(car(pt)) - ox
    dy = float(cadr(pt)) - oy
    list(
      dx * cosN - dy * sinN
      dx * sinN + dy * cosN
    )
  )
)

procedure( _abcRdtLocalToBoard(lx ly ox oy cosP sinP)
  list(
    ox + lx * cosP - ly * sinP
    oy + lx * sinP + ly * cosP
  )
)

procedure( _abcRdtProcessSegmentsToBounds(segs bounds ox oy thetaRad cosN sinN)
  let( (se p1 p2 lp1 lp2 c rad lc lcx lcy a1 a2 k cardBoardRad)
    foreach( seg segs
      cond(
        (seg->isCircle
          c = seg->xy
          rad = if( numberp(seg->radius) then float(seg->radius) else 0.0 )
          when( c && listp(c) && rad >= 0.0
            lc = _abcRdtBoardToLocal(c ox oy cosN sinN)
            lcx = car(lc)
            lcy = cadr(lc)
            bounds = _abcRdtExtendLocalBounds(bounds (lcx - rad) (lcy - rad))
            bounds = _abcRdtExtendLocalBounds(bounds (lcx + rad) (lcy + rad))
          )
        )
        (seg->isArc
          se = seg->startEnd
          c = seg->xy
          rad = if( numberp(seg->radius) then float(seg->radius) else 0.0 )
          when( se && listp(se) && length(se) >= 2
            p1 = car(se)
            p2 = cadr(se)
            when( p1 && listp(p1)
              lp1 = _abcRdtBoardToLocal(p1 ox oy cosN sinN)
              bounds = _abcRdtExtendLocalBounds(bounds car(lp1) cadr(lp1))
            )
            when( p2 && listp(p2)
              lp2 = _abcRdtBoardToLocal(p2 ox oy cosN sinN)
              bounds = _abcRdtExtendLocalBounds(bounds car(lp2) cadr(lp2))
            )
            when( c && listp(c) && p1 && p2 && rad > 0.0
              lc = _abcRdtBoardToLocal(c ox oy cosN sinN)
              lcx = car(lc)
              lcy = cadr(lc)
              a1 = atan2(float(cadr(p1)) - float(cadr(c)) float(car(p1)) - float(car(c)))
              a2 = atan2(float(cadr(p2)) - float(cadr(c)) float(car(p2)) - float(car(c)))
              for( k 0 3
                cardBoardRad = thetaRad + float(k) * (_abcRdtPi / 2.0)
                when( _abcRdtAngleOnArcP(cardBoardRad a1 a2 seg->isClockwise)
                  cond(
                    (k == 0 bounds = _abcRdtExtendLocalBounds(bounds (lcx + rad) lcy))
                    (k == 1 bounds = _abcRdtExtendLocalBounds(bounds lcx (lcy + rad)))
                    (k == 2 bounds = _abcRdtExtendLocalBounds(bounds (lcx - rad) lcy))
                    (k == 3 bounds = _abcRdtExtendLocalBounds(bounds lcx (lcy - rad)))
                  )
                )
              )
            )
          )
        )
        (t
          se = seg->startEnd
          when( se && listp(se) && length(se) >= 2
            p1 = car(se)
            p2 = cadr(se)
            when( p1 && listp(p1)
              lp1 = _abcRdtBoardToLocal(p1 ox oy cosN sinN)
              bounds = _abcRdtExtendLocalBounds(bounds car(lp1) cadr(lp1))
            )
            when( p2 && listp(p2)
              lp2 = _abcRdtBoardToLocal(p2 ox oy cosN sinN)
              bounds = _abcRdtExtendLocalBounds(bounds car(lp2) cadr(lp2))
            )
          )
        )
      )
    )
    bounds
  )
)

procedure( _abcRdtMergeBounds(b1 b2)
  cond(
    (null(b1) b2)
    (null(b2) b1)
    (t
      list(
        min(car(b1) car(b2))
        max(cadr(b1) cadr(b2))
        min(caddr(b1) caddr(b2))
        max(cadddr(b1) cadddr(b2))
      )
    )
  )
)

procedure( _abcRdtIsPathClosed(segs closeTolDu)
  let( (hasCircle firstSeg lastSeg firstSe lastSe pStart pEnd dx dy)
    hasCircle = nil
    foreach( seg segs
      when( seg->isCircle
        hasCircle = t
      )
    )
    if( hasCircle then
      t
    else
      firstSeg = car(segs)
      lastSeg  = car(last(segs))
      firstSe  = (and firstSeg firstSeg->startEnd)
      lastSe   = (and lastSeg lastSeg->startEnd)
      if( firstSe && listp(firstSe) && length(firstSe) >= 2 &&
          lastSe && listp(lastSe) && length(lastSe) >= 2 then
        pStart = car(firstSe)
        pEnd   = cadr(lastSe)
        if( pStart && listp(pStart) && pEnd && listp(pEnd) then
          dx = float(car(pEnd))  - float(car(pStart))
          dy = float(cadr(pEnd)) - float(cadr(pStart))
          sqrt(dx * dx + dy * dy) <= closeTolDu
        else
          nil
        )
      else
        nil
      )
    )
  )
)

procedure( _abcRdtHeLessP(a b)
  float(cadr(a)) < float(cadr(b))
)

procedure( _abcRdtFindVertexOrAdd(px py vCoords nVerts eps)
  let( (found i pt dx dy)
    found = nil
    i = 0
    while( !found && i < nVerts
      pt = vCoords[i]
      dx = px - car(pt)
      dy = py - cadr(pt)
      when( abs(dx) <= eps && abs(dy) <= eps && sqrt(dx * dx + dy * dy) <= eps
        found = i
      )
      i++
    )
    if( fixp(found) then
      list(found nVerts)
    else
      vCoords[nVerts] = list(px py)
      list(nVerts (nVerts + 1))
    )
  )
)

procedure( _abcRdtFindLargestPlanarFace(rawSegs circleFaces eps)
  let( (bestBounds bestArea cf cArea cBounds nRaw segVec i j s1 s2
        x1 y1 x2 y2 ux uy len1 len1Sq x3 y3 x4 y4 vx vy len2
        tList tEps sEps denom tVal sVal qx qy px py dist
        tSorted prevT cleanT k tk1 tk2 subSegs
        vCoords nVerts edgeSeen edges r1 r2 u v ekey
        adj outList vi ptU ptV ang heList
        visitedHe startEdge startU startV dirList dirPair
        curU curV nextV revIdx deg nextIdx heKey
        cycleVerts steps maxSteps closed
        signedArea2 pA pB cycBounds epsArea)
    bestBounds = nil
    bestArea = 0.0
    epsArea = max(1e-8 (eps * eps))

    ; Evaluate candidate full-circle faces
    foreach( cf circleFaces
      cArea = float(car(cf))
      cBounds = cadr(cf)
      when( cBounds && cArea > bestArea && cArea > epsArea
        bestArea = cArea
        bestBounds = cBounds
      )
    )

    nRaw = length(rawSegs)
    when( nRaw > 0 && nRaw <= 250
      ; Store segments in table for indexed O(1) lookup
      segVec = makeTable("rdtSegVec" nil)
      i = 0
      foreach( s1 rawSegs
        segVec[i] = s1
        i++
      )

      ; 1. Split edges at T-junctions and proper interior intersections
      subSegs = nil
      for( i 0 (nRaw - 1)
        s1 = segVec[i]
        x1 = float(car(s1))
        y1 = float(cadr(s1))
        x2 = float(caddr(s1))
        y2 = float(cadddr(s1))
        ux = x2 - x1
        uy = y2 - y1
        len1Sq = ux * ux + uy * uy
        len1 = sqrt(len1Sq)
        when( len1 > eps
          tEps = eps / len1
          tList = list(0.0 1.0)
          for( j 0 (nRaw - 1)
            when( j != i
              s2 = segVec[j]
              x3 = float(car(s2))
              y3 = float(cadr(s2))
              x4 = float(caddr(s2))
              y4 = float(cadddr(s2))

              ; T-junction check for both endpoints of segment j
              foreach( qPt list(list(x3 y3) list(x4 y4))
                qx = car(qPt)
                qy = cadr(qPt)
                tVal = ((qx - x1) * ux + (qy - y1) * uy) / len1Sq
                when( tVal > tEps && tVal < (1.0 - tEps)
                  px = x1 + tVal * ux
                  py = y1 + tVal * uy
                  dist = sqrt((qx - px) * (qx - px) + (qy - py) * (qy - py))
                  when( dist <= eps
                    tList = cons(tVal tList)
                  )
                )
              )

              ; Proper interior segment-segment intersection
              vx = x4 - x3
              vy = y4 - y3
              len2 = sqrt(vx * vx + vy * vy)
              when( len2 > eps
                denom = ux * vy - uy * vx
                when( abs(denom) > 1e-9
                  tVal = ((x3 - x1) * vy - (y3 - y1) * vx) / denom
                  sVal = ((x3 - x1) * uy - (y3 - y1) * ux) / denom
                  sEps = eps / len2
                  when( tVal > tEps && tVal < (1.0 - tEps) && sVal >= -sEps && sVal <= (1.0 + sEps)
                    tList = cons(tVal tList)
                  )
                )
              )
            )
          )

          tSorted = sort(copy(tList) 'lessp)
          cleanT = nil
          prevT = -1.0
          foreach( tVal tSorted
            when( null(cleanT) || (tVal - prevT) > tEps
              cleanT = cons(tVal cleanT)
              prevT = tVal
            )
          )
          cleanT = reverse(cleanT)
          while( cdr(cleanT)
            tk1 = car(cleanT)
            tk2 = cadr(cleanT)
            subSegs = cons(
              list(x1 + tk1 * ux  y1 + tk1 * uy  x1 + tk2 * ux  y1 + tk2 * uy)
              subSegs
            )
            cleanT = cdr(cleanT)
          )
        )
      )

      ; 2. Snap vertices within eps and deduplicate undirected edges
      vCoords = makeTable("rdtVerts" nil)
      nVerts = 0
      edgeSeen = makeTable("rdtEdgeSeen" nil)
      edges = nil
      foreach( s1 subSegs
        r1 = _abcRdtFindVertexOrAdd(car(s1) cadr(s1) vCoords nVerts eps)
        u = car(r1)
        nVerts = cadr(r1)
        r2 = _abcRdtFindVertexOrAdd(caddr(s1) cadddr(s1) vCoords nVerts eps)
        v = car(r2)
        nVerts = cadr(r2)
        when( u != v
          ekey = if( u < v then sprintf(nil "%d_%d" u v) else sprintf(nil "%d_%d" v u) )
          unless( edgeSeen[ekey]
            edgeSeen[ekey] = t
            edges = cons(list(u v) edges)
          )
        )
      )

      ; 3. Build sorted outgoing half-edge adjacency per vertex
      when( edges
        adj = makeTable("rdtAdj" nil)
        foreach( startEdge edges
          u = car(startEdge)
          v = cadr(startEdge)
          ptU = vCoords[u]
          ptV = vCoords[v]
          ang = atan2(cadr(ptV) - cadr(ptU) car(ptV) - car(ptU))
          adj[u] = cons(list(v ang) adj[u])
          ang = atan2(cadr(ptU) - cadr(ptV) car(ptU) - car(ptV))
          adj[v] = cons(list(u ang) adj[v])
        )
        for( vi 0 (nVerts - 1)
          heList = adj[vi]
          when( heList && length(heList) > 1
            adj[vi] = sort(copy(heList) '_abcRdtHeLessP)
          )
        )

        ; 4. Trace all unvisited directed half-edges into minimal CCW bounded faces
        visitedHe = makeTable("rdtVisHe" nil)
        maxSteps = 2 * length(edges) + 4
        foreach( startEdge edges
          dirList = list(
            list(car(startEdge) cadr(startEdge))
            list(cadr(startEdge) car(startEdge))
          )
          foreach( dirPair dirList
            startU = car(dirPair)
            startV = cadr(dirPair)
            heKey = sprintf(nil "%d_%d" startU startV)
            unless( visitedHe[heKey]
              curU = startU
              curV = startV
              cycleVerts = nil
              steps = 0
              closed = nil
              while( !closed && steps < maxSteps
                heKey = sprintf(nil "%d_%d" curU curV)
                if( visitedHe[heKey] then
                  steps = maxSteps
                else
                  visitedHe[heKey] = t
                  cycleVerts = cons(curU cycleVerts)
                  outList = adj[curV]
                  deg = length(outList)
                  revIdx = nil
                  k = 0
                  foreach( he outList
                    when( null(revIdx) && car(he) == curU
                      revIdx = k
                    )
                    k++
                  )
                  if( null(revIdx) || deg == 0 then
                    steps = maxSteps
                  else
                    nextIdx = mod((revIdx - 1 + deg) deg)
                    nextV = car(nth(nextIdx outList))
                    curU = curV
                    curV = nextV
                    steps++
                    when( curU == startU && curV == startV
                      closed = t
                    )
                  )
                )
              )

              when( closed && length(cycleVerts) >= 3
                cycleVerts = reverse(cycleVerts)
                signedArea2 = 0.0
                cycBounds = nil
                let( (vLen idxA ptA ptB)
                  vLen = length(cycleVerts)
                  for( idxA 0 (vLen - 1)
                    ptA = vCoords[nth(idxA cycleVerts)]
                    ptB = vCoords[nth(mod((idxA + 1) vLen) cycleVerts)]
                    signedArea2 = signedArea2 + (car(ptA) * cadr(ptB) - car(ptB) * cadr(ptA))
                    cycBounds = _abcRdtExtendLocalBounds(cycBounds car(ptA) cadr(ptA))
                  )
                )
                ; Keep ONLY positive-area CCW bounded interior faces (discards outer CW face & zero-area spurs)
                cArea = 0.5 * signedArea2
                when( cycBounds && cArea > bestArea && cArea > epsArea
                  bestArea = cArea
                  bestBounds = cycBounds
                )
              )
            )
          )
        )
      )
    )
    bestBounds
  )
)

procedure( _abcRdtComputeOutlineObb(sym outlineLayer)
  let( (targetUpper unitPerMm closeTolDu ox oy thetaDeg thetaRad cosN sinN cosP sinP
        unionBounds rawSegs circleFaceCands circleGeom bestClosedBounds bestClosedArea
        widthSum widthCount outlineWidth
        ch chBounds isClosed chArea bb ll ur corners pt lp
        seg se p1 p2 lp1 lp2 c rad lc lcx lcy a1 a2 spanRad nSteps k ang prevPt curPt
        faceBounds bounds minX maxX minY maxY localW localH localCx localCy boardCenter)
    targetUpper = upperCase(outlineLayer)
    unitPerMm = float(axlMKSConvert(1.0 "mm"))
    when( !numberp(unitPerMm) || unitPerMm <= 0.0
      unitPerMm = 1.0
    )
    closeTolDu = _abcRdtCloseTolMm * unitPerMm

    ox = if( sym->xy && listp(sym->xy) then float(car(sym->xy)) else 0.0 )
    oy = if( sym->xy && listp(sym->xy) then float(cadr(sym->xy)) else 0.0 )
    thetaDeg = if( numberp(sym->rotation) then float(sym->rotation) else 0.0 )
    thetaRad = thetaDeg * _abcRdtDegToRad
    cosN = cos(-thetaRad)
    sinN = sin(-thetaRad)
    cosP = cos(thetaRad)
    sinP = sin(thetaRad)
    unionBounds = nil
    rawSegs = nil
    circleFaceCands = nil
    circleGeom = nil
    bestClosedBounds = nil
    bestClosedArea = 0.0
    widthSum = 0.0
    widthCount = 0

    foreach( ch sym->children
      when( ch && stringp(ch->layer) && upperCase(ch->layer) == targetUpper
        cond(
          (ch->objType == "path" || ch->objType == "shape"
            chBounds = nil
            isClosed = nil
            if( ch->segments && listp(ch->segments) then
              chBounds = _abcRdtProcessSegmentsToBounds(ch->segments nil ox oy thetaRad cosN sinN)
              isClosed = (ch->objType == "shape" || _abcRdtIsPathClosed(ch->segments closeTolDu))
              foreach( seg ch->segments
                when( numberp(seg->width) && float(seg->width) > 0.0
                  widthSum = widthSum + float(seg->width)
                  widthCount++
                )
                cond(
                  (seg->isCircle
                    c = seg->xy
                    rad = if( numberp(seg->radius) then float(seg->radius) else 0.0 )
                    when( c && listp(c) && rad > 0.0
                      lc = _abcRdtBoardToLocal(c ox oy cosN sinN)
                      lcx = car(lc)
                      lcy = cadr(lc)
                      circleFaceCands = cons(
                        list(_abcRdtPi * rad * rad list(lcx - rad lcx + rad lcy - rad lcy + rad))
                        circleFaceCands
                      )
                      circleGeom = cons(list(lcx lcy rad) circleGeom)
                    )
                  )
                  (seg->isArc
                    se = seg->startEnd
                    c = seg->xy
                    rad = if( numberp(seg->radius) then float(seg->radius) else 0.0 )
                    when( se && listp(se) && length(se) >= 2 && c && listp(c) && rad > 0.0
                      p1 = car(se)
                      p2 = cadr(se)
                      when( p1 && listp(p1) && p2 && listp(p2)
                        lp1 = _abcRdtBoardToLocal(p1 ox oy cosN sinN)
                        lp2 = _abcRdtBoardToLocal(p2 ox oy cosN sinN)
                        lc  = _abcRdtBoardToLocal(c  ox oy cosN sinN)
                        lcx = car(lc)
                        lcy = cadr(lc)
                        a1 = atan2(cadr(lp1) - lcy car(lp1) - lcx)
                        a2 = atan2(cadr(lp2) - lcy car(lp2) - lcx)
                        spanRad = if( seg->isClockwise then
                          _abcRdtNormRad2Pi(a1 - a2)
                        else
                          _abcRdtNormRad2Pi(a2 - a1)
                        )
                        when( spanRad < 1e-6
                          spanRad = 2.0 * _abcRdtPi
                        )
                        nSteps = max(6 ceiling(spanRad / (_abcRdtPi / 6.0)))
                        prevPt = lp1
                        for( k 1 nSteps
                          if( k == nSteps then
                            curPt = lp2
                          else
                            ang = if( seg->isClockwise then
                              a1 - spanRad * float(k) / float(nSteps)
                            else
                              a1 + spanRad * float(k) / float(nSteps)
                            )
                            curPt = list(lcx + rad * cos(ang) lcy + rad * sin(ang))
                          )
                          rawSegs = cons(list(car(prevPt) cadr(prevPt) car(curPt) cadr(curPt)) rawSegs)
                          prevPt = curPt
                        )
                      )
                    )
                  )
                  (t
                    se = seg->startEnd
                    when( se && listp(se) && length(se) >= 2
                      p1 = car(se)
                      p2 = cadr(se)
                      when( p1 && listp(p1) && p2 && listp(p2)
                        lp1 = _abcRdtBoardToLocal(p1 ox oy cosN sinN)
                        lp2 = _abcRdtBoardToLocal(p2 ox oy cosN sinN)
                        rawSegs = cons(list(car(lp1) cadr(lp1) car(lp2) cadr(lp2)) rawSegs)
                      )
                    )
                  )
                )
              )
            else
              bb = ch->bBox
              when( bb && listp(bb) && listp(car(bb)) && listp(cadr(bb))
                ll = car(bb)
                ur = cadr(bb)
                corners = list(ll list(car(ur) cadr(ll)) ur list(car(ll) cadr(ur)))
                foreach( pt corners
                  lp = _abcRdtBoardToLocal(pt ox oy cosN sinN)
                  chBounds = _abcRdtExtendLocalBounds(chBounds car(lp) cadr(lp))
                )
                isClosed = (ch->objType == "shape")
              )
            )
            when( chBounds
              unionBounds = _abcRdtMergeBounds(unionBounds chBounds)
              when( isClosed
                chArea = max(0.0 (cadr(chBounds) - car(chBounds))) * max(0.0 (cadddr(chBounds) - caddr(chBounds)))
                when( chArea > bestClosedArea
                  bestClosedArea = chArea
                  bestClosedBounds = chBounds
                )
              )
            )
          )
          (ch->objType != "text" && ch->bBox
            bb = ch->bBox
            when( bb && listp(bb) && listp(car(bb)) && listp(cadr(bb))
              ll = car(bb)
              ur = cadr(bb)
              corners = list(ll list(car(ur) cadr(ll)) ur list(car(ll) cadr(ur)))
              foreach( pt corners
                lp = _abcRdtBoardToLocal(pt ox oy cosN sinN)
                unionBounds = _abcRdtExtendLocalBounds(unionBounds car(lp) cadr(lp))
              )
            )
          )
        )
      )
    )

    outlineWidth = if( widthCount > 0 then widthSum / float(widthCount) else 0.0 )
    faceBounds = _abcRdtFindLargestPlanarFace(rawSegs circleFaceCands closeTolDu)
    bounds = cond(
      (faceBounds faceBounds)
      (bestClosedBounds bestClosedBounds)
      (t unionBounds)
    )

    if( null(bounds) then
      nil
    else
      minX = car(bounds)
      maxX = cadr(bounds)
      minY = caddr(bounds)
      maxY = cadddr(bounds)
      localW = max(0.0 (maxX - minX))
      localH = max(0.0 (maxY - minY))
      localCx = (minX + maxX) / 2.0
      localCy = (minY + maxY) / 2.0
      boardCenter = _abcRdtLocalToBoard(localCx localCy ox oy cosP sinP)
      list(nil
        'center       boardCenter
        'localBounds  list(minX maxX minY maxY)
        'localW       localW
        'localH       localH
        'thetaDeg     thetaDeg
        'outlineWidth outlineWidth
        'rawSegs      rawSegs
        'circleFaces  circleGeom
        'ox           ox
        'oy           oy
        'cosP         cosP
        'sinP         sinP
      )
    )
  )
)

;-----------------------------------------------------------------------------
; Rotation Calculation (longest_side & sym_angle)
;-----------------------------------------------------------------------------

procedure( _abcRdtComputeSymAngleRot(axisDeg isBottom)
  let( (a b)
    a = _abcRdtNormAngle180(axisDeg)
    if( isBottom then
      if( a < 0.0001 then
        0.0
      else
        b = a + 180.0
        if( b >= (225.0 - 0.001) then
          _abcRdtNormAngle360(b)
        else
          _abcRdtNormAngle360(b - 180.0)
        )
      )
    else
      if( a <= (135.0 + 0.001) then
        _abcRdtNormAngle360(a)
      else
        _abcRdtNormAngle360(a + 180.0)
      )
    )
  )
)

procedure( _abcRdtComputeTargetRotation(sym obb isBottom cfg sqTolDu)
  let( (thetaDeg localW localH isSquare longAxisDeg longRad isHoriz)
    thetaDeg = if( numberp(sym->rotation) then float(sym->rotation) else 0.0 )
    if( cfg->rotMode == "sym_angle" then
      if( obb then
        localW = obb->localW
        localH = obb->localH
        isSquare = (abs(localW - localH) <= sqTolDu)
        longAxisDeg = if( isSquare || localW >= localH then thetaDeg else (thetaDeg + 90.0) )
      else
        longAxisDeg = thetaDeg
      )
      _abcRdtComputeSymAngleRot(longAxisDeg isBottom)
    else
      ; longest_side mode
      localW = obb->localW
      localH = obb->localH
      isSquare = (abs(localW - localH) <= sqTolDu)
      if( isSquare then
        isHoriz = t
      else
        longAxisDeg = if( localW > localH then thetaDeg else (thetaDeg + 90.0) )
        longRad = longAxisDeg * _abcRdtDegToRad
        isHoriz = (abs(cos(longRad)) >= (abs(sin(longRad)) - 0.000001))
      )
      if( isBottom then
        float(if( isHoriz then cfg->botHorizDeg else cfg->botVertDeg ))
      else
        float(if( isHoriz then cfg->topHorizDeg else cfg->topVertDeg ))
      )
    )
  )
)

;-----------------------------------------------------------------------------
; Text Block Enumeration & Fit Selection
;-----------------------------------------------------------------------------

procedure( _abcRdtResolveBlockName(id param)
  let( (nm res)
    nm = ""
    when( param && stringp(param->userDefined)
      nm = _abcTrim(param->userDefined)
    )
    when( nm == "" && isCallable('axlDBTextBlockGetName)
      res = errset(axlDBTextBlockGetName(id) nil)
      when( res && stringp(car(res))
        nm = _abcTrim(car(res))
      )
    )
    nm
  )
)

procedure( _abcRdtBlockLargerP(a b)
  let( (ha hb wa wb)
    ha = a->height
    hb = b->height
    if( abs(ha - hb) > 0.000001 then
      ha > hb
    else
      wa = a->width
      wb = b->width
      if( abs(wa - wb) > 0.000001 then
        wa > wb
      else
        a->id > b->id
      )
    )
  )
)

procedure( _abcRdtCollectCandidateBlocks(tbPrefix tbMinId tbMaxId)
  let( (maxCount pfxUpper pfxLen id idStr param nm nmUpper
        w h cs pw cands)
    maxCount = if( isCallable('axlDBGetTextBlockCount) then axlDBGetTextBlockCount() else 64 )
    unless( fixp(maxCount) && maxCount > 0
      maxCount = 64
    )
    pfxUpper = upperCase(_abcTrim(tbPrefix))
    pfxLen = strlen(pfxUpper)
    cands = nil

    for( id tbMinId min(tbMaxId maxCount)
      idStr = sprintf(nil "%d" id)
      param = axlGetParam(strcat("paramTextBlock:" idStr))
      when( param && numberp(param->width) && numberp(param->height)
        nm = _abcRdtResolveBlockName(id param)
        nmUpper = upperCase(nm)
        when( pfxLen == 0 || (strlen(nmUpper) >= pfxLen && substring(nmUpper 1 pfxLen) == pfxUpper)
          w  = float(param->width)
          h  = float(param->height)
          cs = if( numberp(param->charSpace) then float(param->charSpace) else 0.0 )
          pw = if( numberp(param->photoWidth) then float(param->photoWidth) else 0.0 )
          cands = cons(
            list(nil
              'id         id
              'idStr      idStr
              'name       nm
              'width      w
              'height     h
              'charSpace  cs
              'photoWidth pw
            )
            cands
          )
        )
      )
    )
    cands = reverse(cands)
    if( length(cands) > 1 then
      sort(copy(cands) '_abcRdtBlockLargerP)
    else
      cands
    )
  )
)

procedure( _abcRdtGetBlockHeight(tbStr)
  let( (param)
    param = axlGetParam(strcat("paramTextBlock:" _abcTrim(tbStr)))
    if( param && numberp(param->height) then float(param->height) else 0.0 )
  )
)

procedure( _abcRdtPickFittingBlock(refStr obb targetRotDeg marginPct candidates)
  let( (dAngRad c s spanAlong spanPerp outlineW clearLen clearHt scale availLen availHt nChars
        chosen clamped cand textLen textHt smallest)
    dAngRad = (float(targetRotDeg) - obb->thetaDeg) * _abcRdtDegToRad
    c = abs(cos(dAngRad))
    s = abs(sin(dAngRad))
    if( c >= s then
      spanAlong = obb->localW
      spanPerp  = obb->localH
    else
      spanAlong = obb->localH
      spanPerp  = obb->localW
    )
    outlineW = if( numberp(obb->outlineWidth) then float(obb->outlineWidth) else 0.0 )
    clearLen = max(0.0 (spanAlong - outlineW))
    clearHt  = max(0.0 (spanPerp  - outlineW))
    scale = max(0.0 (1.0 - 2.0 * float(marginPct) / 100.0))
    availLen = clearLen * scale
    availHt  = clearHt  * scale
    nChars = strlen(if( stringp(refStr) then refStr else "" ))
    when( nChars < 1
      nChars = 1
    )

    chosen = nil
    clamped = nil
    foreach( cand candidates
      unless( chosen
        textLen = float(nChars) * cand->width + float(max(0 (nChars - 1))) * cand->charSpace + cand->photoWidth
        textHt  = cand->height + cand->photoWidth
        when( textLen <= (availLen + 0.000001) && textHt <= (availHt + 0.000001)
          chosen = cand
        )
      )
    )

    unless( chosen
      ; Small-outline fallback: assign smallest candidate block (last in desc list)
      smallest = car(last(candidates))
      chosen = smallest
      clamped = t
    )

    list(chosen clamped)
  )
)

;-----------------------------------------------------------------------------
; Internal-Line Overlap Avoidance (Auto-Nudge)
;-----------------------------------------------------------------------------

procedure( _abcRdtGetBlockMetrics(tbStr)
  let( (key param w h cs pw)
    key = _abcTrim(tbStr)
    param = axlGetParam(strcat("paramTextBlock:" key))
    w  = if( param && numberp(param->width) then float(param->width) else 0.0 )
    h  = if( param && numberp(param->height) then float(param->height) else 0.0 )
    cs = if( param && numberp(param->charSpace) then float(param->charSpace) else 0.0 )
    pw = if( param && numberp(param->photoWidth) then float(param->photoWidth) else 0.0 )
    list(nil
      'idStr      key
      'width      w
      'height     h
      'charSpace  cs
      'photoWidth pw
    )
  )
)

procedure( _abcRdtSegHitsAabbP(x1 y1 x2 y2 bxMin bxMax byMin byMax)
  let( (dx dy t0 t1 hit p q r)
    if( max(x1 x2) < bxMin || min(x1 x2) > bxMax || max(y1 y2) < byMin || min(y1 y2) > byMax then
      nil
    else
      dx = x2 - x1
      dy = y2 - y1
      t0 = 0.0
      t1 = 1.0
      hit = t
      foreach( pair list(
          list(-dx (x1 - bxMin))
          list( dx (bxMax - x1))
          list(-dy (y1 - byMin))
          list( dy (byMax - y1))
        )
        when( hit
          p = car(pair)
          q = cadr(pair)
          if( abs(p) < 1e-12 then
            when( q < 0.0
              hit = nil
            )
          else
            r = q / p
            if( p < 0.0 then
              if( r > t1 then
                hit = nil
              else
                when( r > t0 t0 = r )
              )
            else
              if( r < t0 then
                hit = nil
              else
                when( r < t1 t1 = r )
              )
            )
          )
        )
      )
      hit && (t0 <= t1)
    )
  )
)

procedure( _abcRdtCircleStrokeHitsAabbP(ccx ccy rad pad halfW halfH)
  let( (clx cly minDist fx fy maxDist)
    clx = min(max(ccx -halfW) halfW)
    cly = min(max(ccy -halfH) halfH)
    minDist = sqrt((ccx - clx) * (ccx - clx) + (ccy - cly) * (ccy - cly))
    fx = max(abs(ccx + halfW) abs(ccx - halfW))
    fy = max(abs(ccy + halfH) abs(ccy - halfH))
    maxDist = sqrt(fx * fx + fy * fy)
    (minDist <= (rad + pad)) && (maxDist >= (rad - pad))
  )
)

procedure( _abcRdtHasInternalOverlapP(candLx candLy textLen textHt localRotDeg obb pad)
  let( (angRad cR sR halfW halfH padW padH hit
        seg dx1 dy1 dx2 dy2 tx1 ty1 tx2 ty2
        cf dcx dcy tcx tcy rad)
    angRad = float(localRotDeg) * _abcRdtDegToRad
    cR = cos(-angRad)
    sR = sin(-angRad)
    halfW = textLen / 2.0
    halfH = textHt / 2.0
    padW = halfW + pad
    padH = halfH + pad
    hit = nil

    foreach( seg obb->rawSegs
      unless( hit
        dx1 = float(car(seg))    - candLx
        dy1 = float(cadr(seg))   - candLy
        dx2 = float(caddr(seg))  - candLx
        dy2 = float(cadddr(seg)) - candLy
        tx1 = dx1 * cR - dy1 * sR
        ty1 = dx1 * sR + dy1 * cR
        tx2 = dx2 * cR - dy2 * sR
        ty2 = dx2 * sR + dy2 * cR
        when( _abcRdtSegHitsAabbP(tx1 ty1 tx2 ty2 -padW padW -padH padH)
          hit = t
        )
      )
    )

    foreach( cf obb->circleFaces
      unless( hit
        dcx = float(car(cf))  - candLx
        dcy = float(cadr(cf)) - candLy
        rad = float(caddr(cf))
        tcx = dcx * cR - dcy * sR
        tcy = dcx * sR + dcy * cR
        when( _abcRdtCircleStrokeHitsAabbP(tcx tcy rad pad halfW halfH)
          hit = t
        )
      )
    )
    hit
  )
)

procedure( _abcRdtGridPtCloserP(a b)
  float(caddr(a)) < float(caddr(b))
)

procedure( _abcRdtAutoNudgeCenter(refStr obb targetRotDeg initCand candidates cfg unitPerMm)
  let( (lb minX maxX minY maxY localCx localCy localRotDeg angRad cA sA
        nChars outlineW pad textLen textHt
        blocksToTry started cand
        halfW halfH extX extY gxMin gxMax gyMin gyMax
        ix iy lx ly dsq gridPts pt
        foundLx foundLy foundBlock boardPt)
    lb = obb->localBounds
    if( null(lb) || (null(obb->rawSegs) && null(obb->circleFaces)) then
      list(obb->center initCand->idStr initCand->height 'clear)
    else
      minX = float(car(lb))
      maxX = float(cadr(lb))
      minY = float(caddr(lb))
      maxY = float(cadddr(lb))
      localCx = (minX + maxX) / 2.0
      localCy = (minY + maxY) / 2.0
      localRotDeg = float(targetRotDeg) - obb->thetaDeg
      angRad = localRotDeg * _abcRdtDegToRad
      cA = abs(cos(angRad))
      sA = abs(sin(angRad))
      nChars = strlen(if( stringp(refStr) then refStr else "" ))
      when( nChars < 1 nChars = 1 )
      outlineW = if( numberp(obb->outlineWidth) then float(obb->outlineWidth) else 0.0 )

      textLen = float(nChars) * initCand->width + float(max(0 (nChars - 1))) * initCand->charSpace + initCand->photoWidth
      textHt  = initCand->height + initCand->photoWidth
      let( (clearSpan maxSafePad)
        clearSpan = max(0.0 (min(obb->localW obb->localH) - outlineW))
        maxSafePad = max(0.02 * unitPerMm (0.12 * clearSpan))
        pad = (outlineW / 2.0) + min(max(0.10 * unitPerMm (0.15 * textHt)) maxSafePad)
      )

      if( !_abcRdtHasInternalOverlapP(localCx localCy textLen textHt localRotDeg obb pad) then
        list(obb->center initCand->idStr initCand->height 'clear)
      else
        ; Build candidate block list (from initCand down to smallest when Fit Text enabled)
        blocksToTry = nil
        if( cfg->fit && candidates then
          started = nil
          foreach( cand candidates
            when( cand->idStr == initCand->idStr
              started = t
            )
            when( started
              blocksToTry = cons(cand blocksToTry)
            )
          )
          blocksToTry = reverse(blocksToTry)
          unless( blocksToTry
            blocksToTry = list(initCand)
          )
        else
          blocksToTry = list(initCand)
        )

        foundLx = nil
        foundLy = nil
        foundBlock = nil

        foreach( cand blocksToTry
          unless( foundBlock
            textLen = float(nChars) * cand->width + float(max(0 (nChars - 1))) * cand->charSpace + cand->photoWidth
            textHt  = cand->height + cand->photoWidth
            let( (clearSpan maxSafePad)
              clearSpan = max(0.0 (min(obb->localW obb->localH) - outlineW))
              maxSafePad = max(0.02 * unitPerMm (0.12 * clearSpan))
              pad = (outlineW / 2.0) + min(max(0.10 * unitPerMm (0.15 * textHt)) maxSafePad)
            )
            halfW = textLen / 2.0
            halfH = textHt / 2.0
            extX = cA * halfW + sA * halfH + pad
            extY = sA * halfW + cA * halfH + pad
            gxMin = minX + extX
            gxMax = maxX - extX
            gyMin = minY + extY
            gyMax = maxY - extY

            when( gxMin <= (gxMax + 0.000001) && gyMin <= (gyMax + 0.000001)
              gridPts = nil
              for( ix 0 10
                lx = gxMin + (gxMax - gxMin) * float(ix) / 10.0
                for( iy 0 10
                  ly = gyMin + (gyMax - gyMin) * float(iy) / 10.0
                  dsq = (lx - localCx) * (lx - localCx) + (ly - localCy) * (ly - localCy)
                  gridPts = cons(list(lx ly dsq) gridPts)
                )
              )
              gridPts = sort(gridPts '_abcRdtGridPtCloserP)
              foreach( pt gridPts
                unless( foundBlock
                  lx = car(pt)
                  ly = cadr(pt)
                  unless( _abcRdtHasInternalOverlapP(lx ly textLen textHt localRotDeg obb pad)
                    foundLx = lx
                    foundLy = ly
                    foundBlock = cand
                  )
                )
              )
            )
          )
        )

        if( foundBlock then
          boardPt = _abcRdtLocalToBoard(foundLx foundLy obb->ox obb->oy obb->cosP obb->sinP)
          list(boardPt foundBlock->idStr foundBlock->height 'nudged)
        else
          list(obb->center initCand->idStr initCand->height 'overlap)
        )
      )
    )
  )
)

;-----------------------------------------------------------------------------
; Symbol Resolution & Per-Symbol Tuning Core
;-----------------------------------------------------------------------------

procedure( _abcRdtIsTextFixed(txt)
  if( txt && txt->prop && txt->prop->FIXED then t else nil )
)

procedure( _abcRdtSymLabel(sym)
  cond(
    (sym && stringp(sym->refdes) && _abcTrim(sym->refdes) != "" _abcTrim(sym->refdes))
    (sym && sym->component && stringp(sym->component->name) && _abcTrim(sym->component->name) != "" _abcTrim(sym->component->name))
    (sym && stringp(sym->name) && _abcTrim(sym->name) != "" _abcTrim(sym->name))
    (t "<symbol>")
  )
)

procedure( _abcRdtResolveSymbolList(design symbolsArg)
  let( (out seen refMap exactMap sym comp refKey resolved skippedNames item)
    out = nil
    seen = makeTable("rdtSymSeen" nil)
    skippedNames = nil

    if( null(symbolsArg) then
      foreach( comp design->components
        sym = comp->symbol
        when( sym && !seen[sym]
          seen[sym] = t
          out = cons(sym out)
        )
      )
    else
      ; Build refdes lookup tables once
      exactMap = makeTable("rdtExactRef" nil)
      refMap   = makeTable("rdtUpperRef" nil)
      foreach( comp design->components
        sym = comp->symbol
        when( sym
          when( stringp(comp->name) && _abcTrim(comp->name) != ""
            exactMap[_abcTrim(comp->name)] = sym
            refMap[upperCase(_abcTrim(comp->name))] = sym
          )
          when( stringp(sym->refdes) && _abcTrim(sym->refdes) != ""
            unless( exactMap[_abcTrim(sym->refdes)]
              exactMap[_abcTrim(sym->refdes)] = sym
            )
            unless( refMap[upperCase(_abcTrim(sym->refdes))]
              refMap[upperCase(_abcTrim(sym->refdes))] = sym
            )
          )
        )
      )

      foreach( item (if listp(symbolsArg) then symbolsArg else list(symbolsArg))
        resolved = nil
        cond(
          (stringp(item)
            refKey = _abcTrim(item)
            resolved = exactMap[refKey]
            unless( resolved
              resolved = refMap[upperCase(refKey)]
            )
            unless( resolved
              skippedNames = cons(refKey skippedNames)
            )
          )
          (item && otherp(item) && stringp(item->objType)
            cond(
              (item->objType == "symbol"
                resolved = item
              )
              (item->objType == "component" && item->symbol
                resolved = item->symbol
              )
              (item->objType == "text" && item->parent && item->parent->objType == "symbol"
                resolved = item->parent
              )
            )
          )
        )
        when( resolved && !seen[resolved]
          seen[resolved] = t
          out = cons(resolved out)
        )
      )
    )
    list(reverse(out) reverse(skippedNames))
  )
)

procedure( _abcRdtTuneTextObject(txt obb targetCenter isBottom targetRotDeg targetBlockStr targetHeight
                                 cfg dxDu dyDu offsetCorrDu)
  let( (targetMir targetJust oldCenter ori res newTxt newCenter
        ctrPt rotRad upX upY targetX targetY curXy moveDx moveDy ok)
    targetMir = if( isBottom then t else nil )
    targetJust = if( cfg->center then
      "CENTER"
    else
      if( stringp(txt->justify) && txt->justify != "" then txt->justify else "LEFT" )
    )
    oldCenter = _abcRdtBBoxCenter(txt->bBox)
    unless( oldCenter
      oldCenter = txt->xy
    )

    ori = make_axlTextOrientation(
      ?textBlock targetBlockStr
      ?rotation  float(targetRotDeg)
      ?mirrored  targetMir
      ?justify   targetJust
    )
    res = axlDBChangeText(txt nil ori)
    newTxt = cond(
      (null(res) nil)
      (listp(res)
        if( listp(car(res)) then caar(res) else car(res) )
      )
      (t res)
    )

    if( !newTxt then
      nil
    else
      ok = t
      if( cfg->center then
        ; Align uppercase cap-height center (y = +height/2 above baseline) with target center.
        ; Using newTxt->xy avoids Allegro's text->bBox lowercase descender padding below baseline.
        ctrPt = if( targetCenter then targetCenter else obb->center )
        rotRad = float(targetRotDeg) * _abcRdtDegToRad
        upX = -sin(rotRad)
        upY =  cos(rotRad)
        targetX = car(ctrPt)  + dxDu + (offsetCorrDu - (targetHeight / 2.0)) * upX
        targetY = cadr(ctrPt) + dyDu + (offsetCorrDu - (targetHeight / 2.0)) * upY
        curXy = newTxt->xy
        when( curXy && listp(curXy)
          moveDx = targetX - float(car(curXy))
          moveDy = targetY - float(cadr(curXy))
          when( abs(moveDx) > 0.000001 || abs(moveDy) > 0.000001
            unless( axlTransformObject(newTxt ?move list(moveDx moveDy))
              ok = nil
            )
          )
        )
      else
        ; Pivot around visual center (midpoint of text->bBox) when Center Text is unchecked
        newCenter = _abcRdtBBoxCenter(newTxt->bBox)
        when( oldCenter && newCenter
          moveDx = float(car(oldCenter))  - float(car(newCenter))
          moveDy = float(cadr(oldCenter)) - float(cadr(newCenter))
          when( abs(moveDx) > 0.000001 || abs(moveDy) > 0.000001
            unless( axlTransformObject(newTxt ?move list(moveDx moveDy))
              ok = nil
            )
          )
        )
      )
      ok
    )
  )
)

procedure( _abcRdtFindClosestPaletteColor(targetR targetG targetB)
  let( (cnt bestIdx bestDist idx rgb dr dg db d2)
    cnt = if( isCallable('axlColorGet) then axlColorGet('count) else 0 )
    unless( fixp(cnt) && cnt > 0
      cnt = 0
    )
    bestIdx = 1
    bestDist = 999999999
    for( idx 1 cnt
      rgb = axlColorGet(idx)
      when( rgb && listp(rgb) && length(rgb) >= 3
        dr = car(rgb)   - targetR
        dg = cadr(rgb)  - targetG
        db = caddr(rgb) - targetB
        d2 = dr * dr + dg * dg + db * db
        when( d2 < bestDist
          bestDist = d2
          bestIdx = idx
        )
      )
    )
    bestIdx
  )
)

procedure( _abcRdtEntryLessP(a b)
  _abcNatLessP(car(a) car(b))
)

procedure( _abcRdtSortEntries(entries)
  if( length(entries) > 1 then
    sort(copy(entries) '_abcRdtEntryLessP)
  else
    entries
  )
)

procedure( _abcRdtClearAllSymbolHighlights(design)
  let( (allObjs seen sym comp)
    allObjs = nil
    seen = makeTable("rdtClrHiSeen" nil)
    when( design
      foreach( sym design->symbols
        when( sym && !seen[sym]
          seen[sym] = t
          allObjs = cons(sym allObjs)
        )
      )
      foreach( comp design->components
        when( comp
          unless( seen[comp]
            seen[comp] = t
            allObjs = cons(comp allObjs)
          )
          when( comp->symbol && !seen[comp->symbol]
            seen[comp->symbol] = t
            allObjs = cons(comp->symbol allObjs)
          )
        )
      )
    )
    when( allObjs
      when( isCallable('axlDehighlightObject)
        axlDehighlightObject(allObjs t)
      )
      when( isCallable('axlClearObjectCustomColor)
        axlClearObjectCustomColor(allObjs)
      )
    )
    t
  )
)

procedure( _abcRdtExecute(symbolsArg cfg @key (quiet nil))
  let( (design candidates candSummary needOutline
        unitPerMm dxDu dyDu offsetCorrDu sqTolDu
        resolvedPair symList unresolvedNames
        processedCount updatedCount skippedCount clampedCount
        nudgedCount overlapCount
        warnings skippedRefdes skippedEntries clampedRefdes nudgedRefdes overlapRefdes
        skippedHighlightSyms verifyHighlightSyms skipSeen verSeen redIdx yellowIdx
        sym refLabel isBottom outlineLayer refdesLayer
        refTexts nonFixedTexts fixedTexts ch obb
        targetRotDeg targetBlockStr targetHeight fitPair chosenCand wasClamped
        nudgeRes targetCenter nudgeStatus
        txt txtLabel tunedAny)
    design = axlDBGetDesign()
    if( !design then
      axlMsgPut("AB-Consult Error: no active design open for RefDes Tune.")
      _abcRecordLastResult("refdes_tune" nil ?errors list("No active design open."))
      nil
    else
      axlDBRefreshId(nil)
      design = axlDBGetDesign()

      ; Collect candidate text blocks upfront when Fit Text is enabled
      candidates = nil
      candSummary = nil
      when( cfg->fit
        candidates = _abcRdtCollectCandidateBlocks(cfg->tbPrefix cfg->tbMinId cfg->tbMaxId)
        foreach( c candidates
          candSummary = cons(
            (if c->name != "" then sprintf(nil "%d:%s" c->id c->name) else sprintf(nil "%d" c->id))
            candSummary
          )
        )
        candSummary = reverse(candSummary)
      )

      if( cfg->fit && null(candidates) then
        let( (errMsg)
          errMsg = sprintf(nil "No text blocks matched prefix \"%s\" in ID range %d..%d for Fit Text."
            cfg->tbPrefix cfg->tbMinId cfg->tbMaxId)
          axlMsgPut("AB-Consult Error [RefDes Tune]: %s" errMsg)
          _abcRecordLastResult(
            "refdes_tune"
            nil
            ?errors list(errMsg)
            ?details list(nil
              'processedCount 0
              'updatedCount 0
              'skippedCount 0
              'clampedCount 0
              'nudgedCount 0
              'overlapCount 0
              'candidateBlocks nil
              'skippedRefdes nil
              'clampedRefdes nil
              'nudgedRefdes nil
              'overlapRefdes nil
            )
          )
          nil
        )
      else
        unitPerMm = float(axlMKSConvert(1.0 "mm"))
        when( !numberp(unitPerMm) || unitPerMm <= 0.0
          unitPerMm = 1.0
        )
        dxDu         = float(cfg->dxMm) * unitPerMm
        dyDu         = float(cfg->dyMm) * unitPerMm
        offsetCorrDu = float(cfg->offsetCorrMm) * unitPerMm
        sqTolDu      = _abcRdtSquareTolMm * unitPerMm

        needOutline = (cfg->center || cfg->fit || (cfg->rotate && cfg->rotMode == "longest_side"))

        resolvedPair = _abcRdtResolveSymbolList(design symbolsArg)
        symList = car(resolvedPair)
        unresolvedNames = cadr(resolvedPair)

        processedCount = 0
        updatedCount   = 0
        skippedCount   = 0
        clampedCount   = 0
        nudgedCount    = 0
        overlapCount   = 0
        warnings       = nil
        skippedRefdes  = nil
        skippedEntries = nil
        clampedRefdes  = nil
        nudgedRefdes   = nil
        overlapRefdes  = nil
        skippedHighlightSyms = nil
        verifyHighlightSyms  = nil
        skipSeen = makeTable("rdtSkipHiSeen" nil)
        verSeen  = makeTable("rdtVerHiSeen" nil)

        foreach( unref unresolvedNames
          skippedCount++
          skippedRefdes = cons(unref skippedRefdes)
          skippedEntries = cons(list(unref "not found") skippedEntries)
          warnings = cons(sprintf(nil "Symbol '%s' not found; skipped." unref) warnings)
        )

        foreach( sym symList
          processedCount++
          refLabel = _abcRdtSymLabel(sym)
          isBottom = if( sym->isMirrored then t else nil )

          cond(
            ((cfg->sideFilter == "top" && isBottom) || (cfg->sideFilter == "bottom" && !isBottom)
              skippedCount++
              skippedRefdes = cons(refLabel skippedRefdes)
              skippedEntries = cons(list(refLabel "side filter") skippedEntries)
            )
            (t
              outlineLayer = if( isBottom then "PACKAGE GEOMETRY/ASSEMBLY_BOTTOM" else "PACKAGE GEOMETRY/ASSEMBLY_TOP" )
              refdesLayer  = if( isBottom then "REF DES/ASSEMBLY_BOTTOM" else "REF DES/ASSEMBLY_TOP" )

              refTexts = nil
              foreach( ch sym->children
                when( ch && ch->objType == "text" && stringp(ch->layer) && upperCase(ch->layer) == refdesLayer
                  refTexts = cons(ch refTexts)
                )
              )
              refTexts = reverse(refTexts)

              if( null(refTexts) then
                skippedCount++
                skippedRefdes = cons(refLabel skippedRefdes)
                skippedEntries = cons(list(refLabel sprintf(nil "no %s text" refdesLayer)) skippedEntries)
                unless( skipSeen[sym]
                  skipSeen[sym] = t
                  skippedHighlightSyms = cons(sym skippedHighlightSyms)
                )
                warnings = cons(sprintf(nil "%s: no %s text found; skipped." refLabel refdesLayer) warnings)
              else
                nonFixedTexts = nil
                fixedTexts = nil
                foreach( txt refTexts
                  if( _abcRdtIsTextFixed(txt) then
                    fixedTexts = cons(txt fixedTexts)
                  else
                    nonFixedTexts = cons(txt nonFixedTexts)
                  )
                )
                nonFixedTexts = reverse(nonFixedTexts)
                fixedTexts = reverse(fixedTexts)

                foreach( txt fixedTexts
                  txtLabel = if( stringp(txt->text) && _abcTrim(txt->text) != "" then _abcTrim(txt->text) else refLabel )
                  skippedCount++
                  skippedRefdes = cons(txtLabel skippedRefdes)
                  skippedEntries = cons(list(txtLabel "FIXED text") skippedEntries)
                  unless( skipSeen[sym]
                    skipSeen[sym] = t
                    skippedHighlightSyms = cons(sym skippedHighlightSyms)
                  )
                  warnings = cons(sprintf(nil "%s: RefDes text has FIXED property; skipped." txtLabel) warnings)
                  axlMsgPut("AB-Consult Warning [RefDes Tune]: %s RefDes text is FIXED; skipped." txtLabel)
                )

                when( nonFixedTexts
                  obb = _abcRdtComputeOutlineObb(sym outlineLayer)
                  if( needOutline && null(obb) then
                    skippedCount++
                    skippedRefdes = cons(refLabel skippedRefdes)
                    skippedEntries = cons(list(refLabel sprintf(nil "no %s outline" outlineLayer)) skippedEntries)
                    unless( skipSeen[sym]
                      skipSeen[sym] = t
                      skippedHighlightSyms = cons(sym skippedHighlightSyms)
                    )
                    warnings = cons(sprintf(nil "%s: no %s outline found; skipped." refLabel outlineLayer) warnings)
                  else
                    tunedAny = nil
                    foreach( txt nonFixedTexts
                      txtLabel = if( stringp(txt->text) && _abcTrim(txt->text) != "" then _abcTrim(txt->text) else refLabel )

                      targetRotDeg = if( cfg->rotate then
                        _abcRdtComputeTargetRotation(sym obb isBottom cfg sqTolDu)
                      else
                        _abcRdtNormAngle360(txt->rotation)
                      )

                      if( cfg->fit then
                        fitPair = _abcRdtPickFittingBlock(txtLabel obb targetRotDeg cfg->marginPct candidates)
                        chosenCand = car(fitPair)
                        wasClamped = cadr(fitPair)

                        ; Priority 1 = largest size; Priority 2 = horizontal (0 deg) if same largest block fits cleanly
                        ; In Follow angle mode, only prefer 0 deg on orthogonal symbols (0/90/180/270) so angled parts like C64 (170 deg) stay aligned
                        when( cfg->rotate && obb && !wasClamped && chosenCand
                          let( (rem90 isOrthoSym horizRotDeg horizFitPair horizCand horizClamped horizOk horizNudge rotNudge)
                            rem90 = _abcRdtNormAngle180(obb->thetaDeg)
                            isOrthoSym = (rem90 < 0.1 || abs(rem90 - 90.0) < 0.1 || abs(rem90 - 180.0) < 0.1)
                            when( cfg->rotMode == "longest_side" || isOrthoSym
                              horizRotDeg = float(if( isBottom then cfg->botHorizDeg else cfg->topHorizDeg ))
                              when( abs(targetRotDeg - horizRotDeg) > 0.01
                                horizFitPair = _abcRdtPickFittingBlock(txtLabel obb horizRotDeg cfg->marginPct candidates)
                                horizCand = car(horizFitPair)
                                horizClamped = cadr(horizFitPair)
                                when( horizCand && !horizClamped && horizCand->id == chosenCand->id
                                  horizOk = t
                                  when( cfg->center
                                    horizNudge = _abcRdtAutoNudgeCenter(txtLabel obb horizRotDeg horizCand candidates cfg unitPerMm)
                                    if( cadddr(horizNudge) == 'center then
                                      horizOk = t
                                    else
                                      rotNudge = _abcRdtAutoNudgeCenter(txtLabel obb targetRotDeg chosenCand candidates cfg unitPerMm)
                                      horizOk = (cadddr(rotNudge) != 'center &&
                                                 cadddr(horizNudge) != 'overlap &&
                                                 cadr(horizNudge) == chosenCand->idStr)
                                    )
                                  )
                                  when( horizOk
                                    targetRotDeg = horizRotDeg
                                  )
                                )
                              )
                            )
                          )
                        )

                        targetBlockStr = chosenCand->idStr
                        targetHeight   = chosenCand->height
                        when( wasClamped
                          clampedCount++
                          clampedRefdes = cons(txtLabel clampedRefdes)
                          warnings = cons(
                            sprintf(nil "%s: outline smaller than smallest candidate block #%s (%s); clamped."
                              txtLabel chosenCand->idStr
                              (if chosenCand->name != "" then chosenCand->name else "unnamed"))
                            warnings
                          )
                        )
                      else
                        targetBlockStr = _abcTrim(txt->textBlock)
                        chosenCand     = _abcRdtGetBlockMetrics(targetBlockStr)
                        targetHeight   = chosenCand->height
                      )

                      targetCenter = if( obb then obb->center else nil )
                      when( cfg->center && obb
                        nudgeRes = _abcRdtAutoNudgeCenter(txtLabel obb targetRotDeg chosenCand candidates cfg unitPerMm)
                        targetCenter   = car(nudgeRes)
                        targetBlockStr = cadr(nudgeRes)
                        targetHeight   = caddr(nudgeRes)
                        nudgeStatus    = cadddr(nudgeRes)
                        cond(
                          (nudgeStatus == 'nudged
                            nudgedCount++
                            nudgedRefdes = cons(txtLabel nudgedRefdes)
                            unless( verSeen[sym]
                              verSeen[sym] = t
                              verifyHighlightSyms = cons(sym verifyHighlightSyms)
                            )
                          )
                          (nudgeStatus == 'overlap
                            overlapCount++
                            overlapRefdes = cons(txtLabel overlapRefdes)
                            unless( verSeen[sym]
                              verSeen[sym] = t
                              verifyHighlightSyms = cons(sym verifyHighlightSyms)
                            )
                          )
                        )
                      )

                      if( _abcRdtTuneTextObject(txt obb targetCenter isBottom targetRotDeg targetBlockStr targetHeight
                                                cfg dxDu dyDu offsetCorrDu) then
                        updatedCount++
                        tunedAny = t
                      else
                        skippedCount++
                        skippedRefdes = cons(txtLabel skippedRefdes)
                        skippedEntries = cons(list(txtLabel "update failed") skippedEntries)
                        unless( skipSeen[sym]
                          skipSeen[sym] = t
                          skippedHighlightSyms = cons(sym skippedHighlightSyms)
                        )
                        warnings = cons(sprintf(nil "%s: failed to update RefDes text." txtLabel) warnings)
                      )
                    )
                    tunedAny
                  )
                )
              )
            )
          )
        )

        warnings             = reverse(warnings)
        skippedRefdes        = reverse(skippedRefdes)
        skippedEntries       = reverse(skippedEntries)
        clampedRefdes        = reverse(clampedRefdes)
        nudgedRefdes         = reverse(nudgedRefdes)
        overlapRefdes        = reverse(overlapRefdes)
        skippedHighlightSyms = reverse(skippedHighlightSyms)
        verifyHighlightSyms  = reverse(verifyHighlightSyms)

        when( updatedCount > 0
          axlDBRefreshId(nil)
        )

        when( cfg->highlightIssues && isCallable('axlCustomColorObject)
          _abcRdtClearAllSymbolHighlights(design)
          when( skippedHighlightSyms
            redIdx = _abcRdtFindClosestPaletteColor(255 0 0)
            axlCustomColorObject(skippedHighlightSyms redIdx)
          )
          when( verifyHighlightSyms
            yellowIdx = _abcRdtFindClosestPaletteColor(255 255 0)
            axlCustomColorObject(verifyHighlightSyms yellowIdx)
          )
          axlVisibleUpdate(t)
        )

        unless( quiet
          axlMsgPut("AB-Consult RefDes Tune: processed=%d, updated=%d, skipped=%d, clamped=%d (side=%s)."
            processedCount updatedCount skippedCount clampedCount cfg->sideFilter)
          when( skippedEntries
            axlMsgPut("AB-Consult RefDes Tune: skipped (%d):" length(skippedEntries))
            foreach( se _abcRdtSortEntries(skippedEntries)
              axlMsgPut("  - %s (%s)" car(se) cadr(se))
            )
          )
          when( nudgedRefdes
            axlMsgPut("AB-Consult RefDes Tune: manual check - nudged off center (%d):" length(nudgedRefdes))
            foreach( r _abcSortNat(nudgedRefdes)
              axlMsgPut("  - %s" r)
            )
          )
          when( overlapRefdes
            axlMsgPut("AB-Consult RefDes Tune: manual check - overlaps internal lines (%d):" length(overlapRefdes))
            foreach( r _abcSortNat(overlapRefdes)
              axlMsgPut("  - %s" r)
            )
          )
        )

        _abcRecordLastResult(
          "refdes_tune"
          t
          ?warnings warnings
          ?details list(nil
            'processedCount          processedCount
            'updatedCount            updatedCount
            'skippedCount            skippedCount
            'clampedCount            clampedCount
            'nudgedCount             nudgedCount
            'overlapCount            overlapCount
            'highlightedSkippedCount (if cfg->highlightIssues then length(skippedHighlightSyms) else 0)
            'highlightedVerifyCount  (if cfg->highlightIssues then length(verifyHighlightSyms) else 0)
            'candidateBlocks         candSummary
            'skippedRefdes           skippedRefdes
            'clampedRefdes           clampedRefdes
            'nudgedRefdes            nudgedRefdes
            'overlapRefdes           overlapRefdes
          )
        )
        t
      )
    )
  )
)

;-----------------------------------------------------------------------------
; Programmatic / Headless API (abcRefdesTuneRun)
;-----------------------------------------------------------------------------

procedure( abcRefdesTuneRun(
  @key (symbols nil)
       (sideFilter nil)
       (rotate 'saved)
       (center 'saved)
       (fit 'saved)
       (dxMm nil)
       (dyMm nil)
       (rotMode nil)
       (topHorizDeg nil)
       (topVertDeg nil)
       (botHorizDeg nil)
       (botVertDeg nil)
       (offsetCorrMm nil)
       (tbPrefix nil)
       (tbMinId nil)
       (tbMaxId nil)
       (marginPct nil)
       (highlightIssues 'saved)
       (interactive nil)
)
  let( (design saved errList
        effSide effRot effCtr effFit effHi
        effDx effDy effRotMode effTH effTV effBH effBV
        effOff effPfx effMinId effMaxId effMgn cfg)
    design = axlDBGetDesign()
    if( !design then
      axlMsgPut("AB-Consult Error: no active design open for RefDes Tune.")
      _abcRecordLastResult("refdes_tune" nil ?errors list("No active design open."))
      nil
    else
      saved = _abcRdtLoadSavedSettings()
      errList = nil

      ; sideFilter
      if( null(sideFilter) then
        effSide = saved->sideFilter
      else
        effSide = _abcRdtNormalizeSideFilter(sideFilter)
        unless( effSide
          errList = cons(sprintf(nil "Invalid sideFilter %L (expected \"both\", \"top\", or \"bottom\")." sideFilter) errList)
        )
      )

      ; rotate / center / fit / highlightIssues
      effRot = if( rotate == 'saved then saved->rotate else (if rotate then t else nil) )
      effCtr = if( center == 'saved then saved->center else (if center then t else nil) )
      effFit = if( fit    == 'saved then saved->fit    else (if fit    then t else nil) )
      effHi  = if( highlightIssues == 'saved then saved->highlightIssues else (if highlightIssues then t else nil) )

      ; dxMm / dyMm / offsetCorrMm
      if( null(dxMm) then
        effDx = saved->dxMm
      else
        effDx = _abcParseFloat(dxMm)
        unless( numberp(effDx)
          errList = cons(sprintf(nil "Invalid dxMm %L (expected numeric mm value)." dxMm) errList)
        )
      )

      if( null(dyMm) then
        effDy = saved->dyMm
      else
        effDy = _abcParseFloat(dyMm)
        unless( numberp(effDy)
          errList = cons(sprintf(nil "Invalid dyMm %L (expected numeric mm value)." dyMm) errList)
        )
      )

      if( null(offsetCorrMm) then
        effOff = saved->offsetCorrMm
      else
        effOff = _abcParseFloat(offsetCorrMm)
        unless( numberp(effOff)
          errList = cons(sprintf(nil "Invalid offsetCorrMm %L (expected numeric mm value)." offsetCorrMm) errList)
        )
      )

      ; rotMode
      if( null(rotMode) then
        effRotMode = saved->rotMode
      else
        effRotMode = _abcRdtNormalizeRotMode(rotMode)
        unless( effRotMode
          errList = cons(sprintf(nil "Invalid rotMode %L (expected \"longest_side\" or \"sym_angle\")." rotMode) errList)
        )
      )

      ; orthogonal angle overrides
      if( null(topHorizDeg) then
        effTH = saved->topHorizDeg
      else
        effTH = _abcRdtNormalizeHorizDeg(topHorizDeg)
        unless( fixp(effTH)
          errList = cons(sprintf(nil "Invalid topHorizDeg %L (expected 0 or 180)." topHorizDeg) errList)
        )
      )

      if( null(topVertDeg) then
        effTV = saved->topVertDeg
      else
        effTV = _abcRdtNormalizeVertDeg(topVertDeg)
        unless( fixp(effTV)
          errList = cons(sprintf(nil "Invalid topVertDeg %L (expected 90 or 270)." topVertDeg) errList)
        )
      )

      if( null(botHorizDeg) then
        effBH = saved->botHorizDeg
      else
        effBH = _abcRdtNormalizeHorizDeg(botHorizDeg)
        unless( fixp(effBH)
          errList = cons(sprintf(nil "Invalid botHorizDeg %L (expected 0 or 180)." botHorizDeg) errList)
        )
      )

      if( null(botVertDeg) then
        effBV = saved->botVertDeg
      else
        effBV = _abcRdtNormalizeVertDeg(botVertDeg)
        unless( fixp(effBV)
          errList = cons(sprintf(nil "Invalid botVertDeg %L (expected 90 or 270)." botVertDeg) errList)
        )
      )

      ; tbPrefix
      if( null(tbPrefix) then
        effPfx = saved->tbPrefix
      else
        if( stringp(tbPrefix) then
          effPfx = _abcTrim(tbPrefix)
        else
          errList = cons(sprintf(nil "Invalid tbPrefix %L (expected string)." tbPrefix) errList)
        )
      )

      ; tbMinId / tbMaxId
      if( null(tbMinId) then
        effMinId = saved->tbMinId
      else
        effMinId = _abcParseInt(tbMinId)
        when( !fixp(effMinId) || effMinId < 1
          errList = cons(sprintf(nil "Invalid tbMinId %L (expected integer >= 1)." tbMinId) errList)
        )
      )

      if( null(tbMaxId) then
        effMaxId = saved->tbMaxId
      else
        effMaxId = _abcParseInt(tbMaxId)
        when( !fixp(effMaxId) || effMaxId < 1
          errList = cons(sprintf(nil "Invalid tbMaxId %L (expected integer >= 1)." tbMaxId) errList)
        )
      )

      when( fixp(effMinId) && fixp(effMaxId) && effMinId > effMaxId
        errList = cons(sprintf(nil "Invalid block ID range: tbMinId (%d) > tbMaxId (%d)." effMinId effMaxId) errList)
      )

      ; marginPct
      if( null(marginPct) then
        effMgn = saved->marginPct
      else
        effMgn = _abcParseFloat(marginPct)
        when( !numberp(effMgn) || effMgn < 0.0 || effMgn > 45.0
          errList = cons(sprintf(nil "Invalid marginPct %L (expected number in 0.0..45.0)." marginPct) errList)
        )
      )

      if( errList then
        errList = reverse(errList)
        foreach( e errList
          axlMsgPut("AB-Consult Error [RefDes Tune]: %s" e)
        )
        _abcRecordLastResult("refdes_tune" nil ?errors errList)
        nil
      else
        cfg = list(nil
          'sideFilter    effSide
          'rotate        effRot
          'center        effCtr
          'fit           effFit
          'dxMm          effDx
          'dyMm          effDy
          'rotMode       effRotMode
          'topHorizDeg   effTH
          'topVertDeg    effTV
          'botHorizDeg   effBH
          'botVertDeg    effBV
          'offsetCorrMm  effOff
          'tbPrefix      effPfx
          'tbMinId         effMinId
          'tbMaxId         effMaxId
          'marginPct       effMgn
          'highlightIssues effHi
        )
        _abcRdtExecute(symbols cfg ?quiet nil)
      )
    )
  )
)

;-----------------------------------------------------------------------------
; Auto Setup Text Blocks (Consolas-Matched Geometric Sizing)
;-----------------------------------------------------------------------------

procedure( abcRefdesTuneAutoSetupBlocks(
  @key (tbPrefix nil)
       (tbMinId nil)
       (tbMaxId nil)
       (minHeightMm 0.10)
       (maxHeightMm 1.00)
       (interactive nil)
)
  let( (design saved errList effPfx effMinId effMaxId effMinH effMaxH
        nBlocks confirmOk curCount prevCount created createFailed
        unitPerMm idx id blkName hMm wMm csMm lsMm pwMm param allOk)
    design = axlDBGetDesign()
    if( !design then
      axlMsgPut("AB-Consult Error [RefDes Tune]: no active design open for Auto Setup.")
      nil
    else
      saved = _abcRdtLoadSavedSettings()
      errList = nil

      if( null(tbPrefix) then
        effPfx = saved->tbPrefix
      else
        if( stringp(tbPrefix) then
          effPfx = _abcTrim(tbPrefix)
        else
          errList = cons(sprintf(nil "Invalid tbPrefix %L (expected string)." tbPrefix) errList)
        )
      )

      if( null(tbMinId) then
        effMinId = saved->tbMinId
      else
        effMinId = _abcParseInt(tbMinId)
        when( !fixp(effMinId) || effMinId < 1
          errList = cons(sprintf(nil "Invalid tbMinId %L (expected integer >= 1)." tbMinId) errList)
        )
      )

      if( null(tbMaxId) then
        effMaxId = saved->tbMaxId
      else
        effMaxId = _abcParseInt(tbMaxId)
        when( !fixp(effMaxId) || effMaxId < 1
          errList = cons(sprintf(nil "Invalid tbMaxId %L (expected integer >= 1)." tbMaxId) errList)
        )
      )

      when( fixp(effMinId) && fixp(effMaxId) && effMinId > effMaxId
        errList = cons(sprintf(nil "Invalid block ID range: tbMinId (%d) > tbMaxId (%d)." effMinId effMaxId) errList)
      )

      effMinH = _abcParseFloat(minHeightMm)
      when( !numberp(effMinH) || effMinH <= 0.0
        errList = cons(sprintf(nil "Invalid minHeightMm %L (expected number > 0.0)." minHeightMm) errList)
      )

      effMaxH = _abcParseFloat(maxHeightMm)
      when( !numberp(effMaxH) || effMaxH <= 0.0
        errList = cons(sprintf(nil "Invalid maxHeightMm %L (expected number > 0.0)." maxHeightMm) errList)
      )

      when( numberp(effMinH) && numberp(effMaxH) && effMinH > effMaxH
        errList = cons(sprintf(nil "Invalid height range: minHeightMm (%.3f) > maxHeightMm (%.3f)." effMinH effMaxH) errList)
      )

      if( errList then
        foreach( e reverse(errList)
          axlMsgPut("AB-Consult Error [RefDes Tune]: %s" e)
        )
        nil
      else
        nBlocks = effMaxId - effMinId + 1
        confirmOk = t
        when( interactive
          confirmOk = axlUIYesNo(
            sprintf(nil "Auto Setup will overwrite text blocks %d..%d (%d blocks) with Consolas-matched %s00..%s%02d (%.2f..%.2f mm).\n\nContinue? (Remember to save .brd to persist.)"
              effMinId effMaxId nBlocks effPfx effPfx (nBlocks - 1) effMinH effMaxH)
            "AB-Consult - RefDes Tune Auto Setup"
          )
        )
        if( !confirmOk then
          axlMsgPut("AB-Consult RefDes Tune: Auto Setup cancelled.")
          nil
        else
          curCount = if( isCallable('axlDBGetTextBlockCount) then axlDBGetTextBlockCount() else 0 )
          unless( fixp(curCount) curCount = 0 )
          createFailed = nil
          when( curCount < effMaxId
            if( isCallable('axlDBTextBlockCreate) then
              while( !createFailed && curCount < effMaxId
                prevCount = curCount
                created = errset(axlDBTextBlockCreate(1) nil)
                curCount = axlDBGetTextBlockCount()
                when( !(created && car(created)) || !fixp(curCount) || curCount <= prevCount
                  createFailed = t
                )
              )
            else
              createFailed = t
            )
          )
          if( createFailed || curCount < effMaxId then
            axlMsgPut("AB-Consult Error [RefDes Tune]: board has only %d text block(s) and could not create up to ID %d."
              (if fixp(curCount) then curCount else 0) effMaxId)
            nil
          else
            unitPerMm = float(axlMKSConvert(1.0 "mm"))
            when( !numberp(unitPerMm) || unitPerMm <= 0.0
              unitPerMm = 1.0
            )
            allOk = t
            for( idx 0 (nBlocks - 1)
              id = effMinId + idx
              blkName = sprintf(nil "%s%02d" effPfx idx)
              hMm = if( nBlocks == 1 then
                effMinH
              else
                effMinH * expt(effMaxH / effMinH float(idx) / float(nBlocks - 1))
              )
              wMm  = hMm / 1.3
              csMm = wMm / 8.0
              lsMm = 1.3 * hMm
              pwMm = wMm / 6.0

              param = axlGetParam(sprintf(nil "paramTextBlock:%d" id))
              if( param then
                param->height     = hMm  * unitPerMm
                param->width      = wMm  * unitPerMm
                param->charSpace  = csMm * unitPerMm
                param->lineSpace  = lsMm * unitPerMm
                param->photoWidth = pwMm * unitPerMm
                unless( axlSetParam(param)
                  axlMsgPut("AB-Consult Error [RefDes Tune]: axlSetParam failed for text block %d." id)
                  allOk = nil
                )
                when( isCallable('axlDBTextBlockSetName)
                  unless( axlDBTextBlockSetName(id blkName)
                    axlMsgPut("AB-Consult Warning [RefDes Tune]: could not set name '%s' on text block %d." blkName id)
                  )
                )
              else
                axlMsgPut("AB-Consult Error [RefDes Tune]: text block %d not found." id)
                allOk = nil
              )
            )
            when( allOk
              axlMsgPut("AB-Consult RefDes Tune: configured text blocks %d..%d (%s00..%s%02d, %.2f..%.2f mm Consolas-matched)."
                effMinId effMaxId effPfx effPfx (nBlocks - 1) effMinH effMaxH)
            )
            allOk
          )
        )
      )
    )
  )
)

;-----------------------------------------------------------------------------
; Interactive Options Side Panel & Canvas Selection Loop
;-----------------------------------------------------------------------------

procedure( _abcRdtSyncFormEnableStates(fw)
  let( (ctrOn rotOn longestOn fitOn)
    when( fw
      ctrOn = if( axlFormGetField(fw "opt_center") then t else nil )
      rotOn = if( axlFormGetField(fw "opt_rotate") then t else nil )
      longestOn = if( axlFormGetField(fw "rot_longest") then t else nil )
      fitOn = if( axlFormGetField(fw "opt_fit") then t else nil )

      axlFormSetFieldEditable(fw "dx_mm" ctrOn)
      axlFormSetFieldEditable(fw "dy_mm" ctrOn)
      axlFormSetFieldEditable(fw "offset_corr_mm" ctrOn)

      axlFormSetFieldEditable(fw "rot_longest" rotOn)
      axlFormSetFieldEditable(fw "rot_sym" rotOn)
      axlFormSetFieldEditable(fw "top_horiz_deg" (rotOn && longestOn))
      axlFormSetFieldEditable(fw "top_vert_deg"  (rotOn && longestOn))
      axlFormSetFieldEditable(fw "bot_horiz_deg" (rotOn && longestOn))
      axlFormSetFieldEditable(fw "bot_vert_deg"  (rotOn && longestOn))

      axlFormSetFieldEditable(fw "tb_prefix" fitOn)
      axlFormSetFieldEditable(fw "tb_min_id" fitOn)
      axlFormSetFieldEditable(fw "tb_max_id" fitOn)
      axlFormSetFieldEditable(fw "auto_setup_btn" fitOn)
      axlFormSetFieldEditable(fw "margin_pct" fitOn)
    )
  )
)

procedure( _abcRdtPopulateForm(fw cfg)
  when( fw && cfg
    axlFormSetField(fw "side_filter" cfg->sideFilter)
    axlFormSetField(fw "opt_highlight" cfg->highlightIssues)
    axlFormSetField(fw "opt_rotate" cfg->rotate)
    axlFormSetField(fw "opt_center" cfg->center)
    axlFormSetField(fw "dx_mm" sprintf(nil "%.2f" float(cfg->dxMm)))
    axlFormSetField(fw "dy_mm" sprintf(nil "%.2f" float(cfg->dyMm)))
    axlFormSetField(fw "opt_fit" cfg->fit)
    axlFormSetField(fw "rot_longest" (cfg->rotMode == "longest_side"))
    axlFormSetField(fw "rot_sym"     (cfg->rotMode == "sym_angle"))
    axlFormSetField(fw "top_horiz_deg" sprintf(nil "%d" cfg->topHorizDeg))
    axlFormSetField(fw "top_vert_deg"  sprintf(nil "%d" cfg->topVertDeg))
    axlFormSetField(fw "bot_horiz_deg" sprintf(nil "%d" cfg->botHorizDeg))
    axlFormSetField(fw "bot_vert_deg"  sprintf(nil "%d" cfg->botVertDeg))
    axlFormSetField(fw "offset_corr_mm" sprintf(nil "%.2f" float(cfg->offsetCorrMm)))
    axlFormSetField(fw "tb_prefix" cfg->tbPrefix)
    axlFormSetField(fw "tb_min_id" sprintf(nil "%d" cfg->tbMinId))
    axlFormSetField(fw "tb_max_id" sprintf(nil "%d" cfg->tbMaxId))
    axlFormSetField(fw "margin_pct" sprintf(nil "%.1f" float(cfg->marginPct)))
    _abcRdtSyncFormEnableStates(fw)
  )
)

procedure( _abcRdtReadFormCfg(fw)
  let( (side rotMode dx dy off th tv bh bv pfx minId maxId mgn errs)
    errs = nil
    side = _abcRdtNormalizeSideFilter(axlFormGetField(fw "side_filter"))
    unless( side side = "both" )

    rotMode = if( axlFormGetField(fw "rot_sym") then "sym_angle" else "longest_side" )

    dx = _abcParseFloat(axlFormGetField(fw "dx_mm"))
    unless( numberp(dx)
      errs = cons("Dx (mm) must be a valid number." errs)
    )
    dy = _abcParseFloat(axlFormGetField(fw "dy_mm"))
    unless( numberp(dy)
      errs = cons("Dy (mm) must be a valid number." errs)
    )
    off = _abcParseFloat(axlFormGetField(fw "offset_corr_mm"))
    unless( numberp(off)
      errs = cons("Offset (mm) must be a valid number." errs)
    )

    th = _abcRdtNormalizeHorizDeg(axlFormGetField(fw "top_horiz_deg"))
    unless( fixp(th) th = 0 )
    tv = _abcRdtNormalizeVertDeg(axlFormGetField(fw "top_vert_deg"))
    unless( fixp(tv) tv = 90 )
    bh = _abcRdtNormalizeHorizDeg(axlFormGetField(fw "bot_horiz_deg"))
    unless( fixp(bh) bh = 0 )
    bv = _abcRdtNormalizeVertDeg(axlFormGetField(fw "bot_vert_deg"))
    unless( fixp(bv) bv = 270 )

    pfx = _abcTrim(axlFormGetField(fw "tb_prefix"))
    minId = _abcParseInt(axlFormGetField(fw "tb_min_id"))
    maxId = _abcParseInt(axlFormGetField(fw "tb_max_id"))
    when( !fixp(minId) || minId < 1
      errs = cons("Block ID min must be an integer >= 1." errs)
    )
    when( !fixp(maxId) || maxId < 1
      errs = cons("Block ID max must be an integer >= 1." errs)
    )
    when( fixp(minId) && fixp(maxId) && minId > maxId
      errs = cons("Block ID min cannot exceed Block ID max." errs)
    )

    mgn = _abcParseFloat(axlFormGetField(fw "margin_pct"))
    when( !numberp(mgn) || mgn < 0.0 || mgn > 45.0
      errs = cons("Margin (%) must be a number between 0.0 and 45.0." errs)
    )

    if( errs then
      list(nil reverse(errs))
    else
      list(
        list(nil
          'sideFilter    side
          'rotate        (if axlFormGetField(fw "opt_rotate") then t else nil)
          'center        (if axlFormGetField(fw "opt_center") then t else nil)
          'fit           (if axlFormGetField(fw "opt_fit") then t else nil)
          'dxMm          dx
          'dyMm          dy
          'rotMode       rotMode
          'topHorizDeg   th
          'topVertDeg    tv
          'botHorizDeg   bh
          'botVertDeg    bv
          'offsetCorrMm  off
          'tbPrefix      pfx
          'tbMinId         minId
          'tbMaxId         maxId
          'marginPct       mgn
          'highlightIssues (if axlFormGetField(fw "opt_highlight") then t else nil)
        )
        nil
      )
    )
  )
)

procedure( _abcRdtInteractiveOops()
  if( _abcRdtTxnMark then
    if( axlDBTransactionOops(_abcRdtTxnMark) then
      when( _abcRdtSavedCfgThisSession
        _abcRdtSaveSettings(_abcRdtSavedCfgThisSession)
      )
      when( _abcRdtAutoSetupArgsThisSession
        abcRefdesTuneAutoSetupBlocks(
          ?tbPrefix car(_abcRdtAutoSetupArgsThisSession)
          ?tbMinId  cadr(_abcRdtAutoSetupArgsThisSession)
          ?tbMaxId  caddr(_abcRdtAutoSetupArgsThisSession)
          ?interactive nil
        )
      )
      axlMsgPut("AB-Consult RefDes Tune: reverted last action (Oops).")
    else
      axlMsgPut("AB-Consult RefDes Tune: nothing left to Oops.")
    )
  else
    axlMsgPut("AB-Consult RefDes Tune: nothing left to Oops.")
  )
  axlClearSelSet()
)

procedure( _abcRdtInteractiveDone()
  when( _abcRdtTxnMark
    axlDBTransactionCommit(_abcRdtTxnMark)
    _abcRdtTxnMark = nil
  )
  _abcRdtNotDone = nil
  axlClearSelSet()
  axlFinishEnterFun()
)

procedure( _abcRdtInteractiveCancel()
  when( _abcRdtTxnMark
    axlDBTransactionRollback(_abcRdtTxnMark)
    _abcRdtTxnMark = nil
  )
  when( _abcRdtSavedCfgThisSession
    _abcRdtSaveSettings(_abcRdtSavedCfgThisSession)
  )
  when( _abcRdtAutoSetupArgsThisSession
    abcRefdesTuneAutoSetupBlocks(
      ?tbPrefix car(_abcRdtAutoSetupArgsThisSession)
      ?tbMinId  cadr(_abcRdtAutoSetupArgsThisSession)
      ?tbMaxId  caddr(_abcRdtAutoSetupArgsThisSession)
      ?interactive nil
    )
  )
  _abcRdtNotDone = nil
  axlClearSelSet()
  axlCancelEnterFun()
  axlMsgPut("AB-Consult RefDes Tune: cancelled (changes reverted).")
)

procedure( _abcRdtFormCallback(fw)
  let( (parsed cfg errs pfx minId maxId)
    case( fw->curField
      (("opt_rotate" "opt_center" "opt_fit" "rot_longest" "rot_sym")
        _abcRdtSyncFormEnableStates(fw)
      )
      ("auto_setup_btn"
        pfx = _abcTrim(axlFormGetField(fw "tb_prefix"))
        minId = _abcParseInt(axlFormGetField(fw "tb_min_id"))
        maxId = _abcParseInt(axlFormGetField(fw "tb_max_id"))
        errs = nil
        when( !fixp(minId) || minId < 1
          errs = cons("Block ID min must be an integer >= 1." errs)
        )
        when( !fixp(maxId) || maxId < 1
          errs = cons("Block ID max must be an integer >= 1." errs)
        )
        when( fixp(minId) && fixp(maxId) && minId > maxId
          errs = cons("Block ID min cannot exceed Block ID max." errs)
        )
        if( errs then
          foreach( e reverse(errs)
            axlMsgPut("AB-Consult Error [RefDes Tune]: %s" e)
          )
        else
          when( abcRefdesTuneAutoSetupBlocks(?tbPrefix pfx ?tbMinId minId ?tbMaxId maxId ?interactive t)
            _abcRdtAutoSetupArgsThisSession = list(pfx minId maxId)
          )
        )
      )
      ("apply_all_btn"
        parsed = _abcRdtReadFormCfg(fw)
        cfg = car(parsed)
        errs = cadr(parsed)
        if( errs then
          foreach( e errs
            axlMsgPut("AB-Consult Error [RefDes Tune]: %s" e)
          )
        else
          when( _abcRdtTxnMark
            axlDBTransactionMark(_abcRdtTxnMark)
          )
          _abcRdtExecute(nil cfg ?quiet nil)
        )
      )
      ("save_btn"
        parsed = _abcRdtReadFormCfg(fw)
        cfg = car(parsed)
        errs = cadr(parsed)
        if( errs then
          foreach( e errs
            axlMsgPut("AB-Consult Error [RefDes Tune]: %s" e)
          )
        else
          if( _abcRdtSaveSettings(cfg) then
            _abcRdtSavedCfgThisSession = cfg
            axlMsgPut("AB-Consult RefDes Tune: saved settings to [refdes_tune] in ABC_SETTINGS.")
          else
            axlMsgPut("AB-Consult Error [RefDes Tune]: failed to save settings.")
          )
        )
      )
      ("done_btn"
        _abcRdtInteractiveDone()
      )
    )
  )
)

procedure( _abcRdtRunInteractive()
  let( (design savedEnabled savedOnButtons oldPopup popup initCfg fw selOk selObjs parsed cfg errs)
    design = axlDBGetDesign()
    if( !design then
      axlMsgPut("AB-Consult Error: no active design open for RefDes Tune.")
      _abcRecordLastResult("refdes_tune" nil ?errors list("No active design open."))
      nil
    else
      savedEnabled = axlGetFindFilter(nil)
      savedOnButtons = axlGetFindFilter(t)
      oldPopup = nil
      _abcRdtNotDone = t
      _abcRdtTxnMark = nil
      _abcRdtActiveForm = nil
      _abcRdtSavedCfgThisSession = nil
      _abcRdtAutoSetupArgsThisSession = nil
      _abcRdtFormSym = gensym('abcRdtOpts)
      set(_abcRdtFormSym nil)

      unwindProtect(
        progn(
          axlClearSelSet()
          axlSetFindFilter(
            ?enabled '("NOALL" "SYMBOLS" "TEXT")
            ?onButtons '("NOALL" "SYMBOLS" "TEXT")
          )
          popup = axlUIPopupDefine(
            nil
            list(
              list("Done"   '_abcRdtInteractiveDone)
              list("Oops"   '_abcRdtInteractiveOops)
              list("Cancel" '_abcRdtInteractiveCancel)
            )
          )
          oldPopup = axlUIPopupSet(popup)

          initCfg = _abcRdtLoadSavedSettings()
          fw = axlMiniStatusLoad(_abcRdtFormSym list(_abcRdtFormName _abcRdtOptionsFormDefn) '_abcRdtFormCallback t)
          _abcRdtActiveForm = fw
          when( fw
            _abcRdtPopulateForm(fw initCfg)
          )
          when( isCallable('axlControlRaise)
            errset(axlControlRaise('options) nil)
          )

          _abcRdtTxnMark = axlDBTransactionStart()

          while( _abcRdtNotDone
            selOk = axlSelect(?prompt "RefDes Tune: click or drag-box components (RMB: Done / Oops / Cancel)")
            when( _abcRdtNotDone && selOk
              selObjs = axlGetSelSet()
              axlClearSelSet()
              when( selObjs && _abcRdtActiveForm
                parsed = _abcRdtReadFormCfg(_abcRdtActiveForm)
                cfg = car(parsed)
                errs = cadr(parsed)
                if( errs then
                  foreach( e errs
                    axlMsgPut("AB-Consult Error [RefDes Tune]: %s" e)
                  )
                else
                  ; Batch -> Side applies to Apply to All / batch only; canvas picks always tune selected components
                  cfg->sideFilter = "both"
                  when( _abcRdtTxnMark
                    axlDBTransactionMark(_abcRdtTxnMark)
                  )
                  _abcRdtExecute(selObjs cfg ?quiet nil)
                )
              )
            )
          )
          t
        )
        progn(
          when( _abcRdtTxnMark
            axlDBTransactionCommit(_abcRdtTxnMark)
            _abcRdtTxnMark = nil
          )
          _abcRdtNotDone = nil
          _abcRdtActiveForm = nil
          _abcRdtSavedCfgThisSession = nil
          _abcRdtAutoSetupArgsThisSession = nil
          when( _abcRdtFormSym
            set(_abcRdtFormSym nil)
            _abcRdtFormSym = nil
          )
          axlClearSelSet()
          when( oldPopup
            axlUIPopupSet(oldPopup)
          )
          axlSetFindFilter(
            ?enabled (if savedEnabled then cons("NOALL" savedEnabled) else '("NOALL"))
            ?onButtons (if savedOnButtons then cons("NOALL" savedOnButtons) else '("NOALL"))
          )
        )
      )
    )
  )
)

;-----------------------------------------------------------------------------
; Command Entry Point & Registration (abc_refdes_tune)
;-----------------------------------------------------------------------------

procedure( abcRefdesTuneCmd(@rest args)
  let( (errMsg)
    cond(
      (null(args)
        _abcRdtRunInteractive()
      )
      (length(args) == 1 && _abcIsBatchModeArg(car(args))
        abcRefdesTuneRun(?interactive nil)
      )
      (t
        errMsg = sprintf(nil "Unknown or excess argument(s) %L (use no args for interactive Options panel, or 'batch')." args)
        axlMsgPut("AB-Consult Error [RefDes Tune]: %s" errMsg)
        _abcRecordLastResult("refdes_tune" nil ?errors list(errMsg))
        nil
      )
    )
  )
)

axlCmdRegister(
  "abc_refdes_tune"
  'abcRefdesTuneCmd
  ?cmdType "interactive"
  ?doneCmd '_abcRdtInteractiveDone
  ?cancelCmd '_abcRdtInteractiveCancel
  ?undo t
)
