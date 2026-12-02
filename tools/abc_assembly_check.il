;=============================================================================
; AB-Consult - Assembly Drawing Checker Tool (Cadence PCB Editor 23.1)
; Strictly read-only console checker for assembly drawing rules:
;   1. All lines on PACKAGE GEOMETRY/ASSEMBLY* and BOARD GEOMETRY/ASSEMBLY*
;      must have width 0.1 mm (+/- 0.005 mm).
;   2. No shapes allowed on PACKAGE GEOMETRY/ASSEMBLY* and
;      BOARD GEOMETRY/ASSEMBLY*.
;   3. All REF DES/ASSEMBLY_TOP and REF DES/ASSEMBLY_BOTTOM text objects
;      must use a named text block starting with "ASM_" (case-insensitive).
;   4. RefDes text rotation (full 180-deg readable half-plane):
;      - TOP:    0..90 deg OK; >90..135 or 315..<360 deg WARN; else ERROR.
;      - BOTTOM: 270..360 deg (or 0 deg) OK; 225..<270 or >0..45 deg WARN; else ERROR.
;=============================================================================

_abcAsmTargetLineWidthMm = 0.1
_abcAsmLineWidthTolMm    = 0.005
_abcAsmAngleEpsDeg       = 0.001

procedure( _abcAsmCollectGeomLayers()
  let( (out grp sub lay upperSub)
    out = nil
    foreach( cls '("PACKAGE GEOMETRY" "BOARD GEOMETRY")
      grp = axlGetParam(strcat("paramLayerGroup:" cls))
      when( grp && grp->groupMembers
        foreach( sub grp->groupMembers
          when( stringp(sub)
            upperSub = upperCase(_abcTrim(sub))
            when( strlen(upperSub) >= 8 && substring(upperSub 1 8) == "ASSEMBLY"
              lay = strcat(cls "/" sub)
              when( axlIsLayer(lay)
                out = cons(lay out)
              )
            )
          )
        )
      )
    )
    _abcSortNat(reverse(out))
  )
)

procedure( _abcAsmCollectRefdesLayers()
  let( (out)
    out = nil
    foreach( lay '("REF DES/ASSEMBLY_TOP" "REF DES/ASSEMBLY_BOTTOM")
      when( axlIsLayer(lay)
        out = cons(lay out)
      )
    )
    reverse(out)
  )
)

procedure( _abcAsmOwnerLabel(obj)
  let( (par label)
    par = (and obj obj->parent)
    label = nil
    when( par
      cond(
        (stringp(par->refdes) && _abcTrim(par->refdes) != ""
          label = _abcTrim(par->refdes)
        )
        (stringp(par->name) && _abcTrim(par->name) != ""
          label = _abcTrim(par->name)
        )
        (t
          label = "<symbol>"
        )
      )
    )
    if( label then label else "<board>" )
  )
)

procedure( _abcAsmFormatXY(xy)
  if( xy && listp(xy) && numberp(car(xy)) && numberp(cadr(xy)) then
    sprintf(nil "(%.2f %.2f)" float(car(xy)) float(cadr(xy)))
  else
    "(? ?)"
  )
)

procedure( _abcAsmEscapeHtml(str)
  let( (s)
    s = if( stringp(str) then str else "" )
    s = _abcReplaceToken(s "&" "&amp;")
    s = _abcReplaceToken(s "<" "&lt;")
    s = _abcReplaceToken(s ">" "&gt;")
    s = _abcReplaceToken(s "\"" "&quot;")
    s
  )
)

procedure( _abcAsmHtmlProbeLink(xy label)
  let( (escLabel)
    escLabel = _abcAsmEscapeHtml(label)
    if( xy && listp(xy) && numberp(car(xy)) && numberp(cadr(xy)) then
      sprintf(nil "<a href=\"xprobe:xy:%.2f,%.2f\">%s</a>"
        float(car(xy)) float(cadr(xy)) escLabel)
    else
      escLabel
    )
  )
)

procedure( _abcAsmAppendHtmlTable(out entries severityBadge severityClass showLayer detailHeader)
  let( (rank bucket owner lay detail xy locText)
    foreach( rank '(0 1 2)
      bucket = nil
      foreach( e entries
        when( car(e) == rank
          bucket = cons(e bucket)
        )
      )
      when( bucket
        bucket = reverse(bucket)
        out = cons(sprintf(nil "<h4>%s (%d)</h4>" _abcAsmSideHeading(rank) length(bucket)) out)
        out = cons("<table>" out)
        if( showLayer then
          if( detailHeader != "" then
            out = cons(sprintf(nil "<tr><th>Severity</th><th>Owner</th><th>Layer</th><th>%s</th><th>Location</th></tr>" detailHeader) out)
          else
            out = cons("<tr><th>Severity</th><th>Owner</th><th>Layer</th><th>Location</th></tr>" out)
          )
        else
          out = cons(sprintf(nil "<tr><th>Severity</th><th>RefDes</th><th>%s</th><th>Location</th></tr>" detailHeader) out)
        )
        foreach( e bucket
          owner = cadr(e)
          lay = caddr(e)
          detail = nth(4 e)
          xy = nth(5 e)
          locText = _abcAsmFormatXY(xy)
          if( showLayer then
            if( detailHeader != "" then
              out = cons(
                sprintf(nil "<tr><td><span class=\"badge %s\">%s</span></td><td>%s</td><td>%s</td><td class=\"mono\">%s</td><td>%s</td></tr>"
                  severityClass severityBadge
                  _abcAsmHtmlProbeLink(xy owner)
                  _abcAsmEscapeHtml(lay)
                  _abcAsmEscapeHtml(detail)
                  _abcAsmHtmlProbeLink(xy locText))
                out
              )
            else
              out = cons(
                sprintf(nil "<tr><td><span class=\"badge %s\">%s</span></td><td>%s</td><td>%s</td><td>%s</td></tr>"
                  severityClass severityBadge
                  _abcAsmHtmlProbeLink(xy owner)
                  _abcAsmEscapeHtml(lay)
                  _abcAsmHtmlProbeLink(xy locText))
                out
              )
            )
          else
            out = cons(
              sprintf(nil "<tr><td><span class=\"badge %s\">%s</span></td><td>%s</td><td>%s</td><td>%s</td></tr>"
                severityClass severityBadge
                _abcAsmHtmlProbeLink(xy owner)
                _abcAsmEscapeHtml(detail)
                _abcAsmHtmlProbeLink(xy locText))
              out
            )
          )
        )
        out = cons("</table>" out)
      )
    )
    out
  )
)

procedure( _abcAsmBuildHtmlReport(designName geomLayers refdesLayers
                                  lineCount lineErrors shapeErrors
                                  refdesCount textBlockErrors
                                  rotErrors rotWarnings
                                  targetMm tolMm totalErrors totalWarnings allOk)
  let( (out)
    out = nil
    out = cons("<HTML>" out)
    out = cons("<head>" out)
    out = cons("<meta charset=\"utf-8\">" out)
    out = cons("<style>" out)
    out = cons("  body { font-family: Segoe UI, Arial, sans-serif; color: #222; margin: 18px; }" out)
    out = cons("  h2 { font-size: 135%; margin: 0 0 6px 0; }" out)
    out = cons("  .meta { color: #555; font-size: 92%; margin-bottom: 14px; line-height: 1.5; }" out)
    out = cons("  .summary { padding: 10px 14px; border-radius: 4px; font-weight: 600; margin-bottom: 16px; }" out)
    out = cons("  .summary.fail { background: #fdecea; color: #b71c1c; border: 1px solid #f5c6cb; }" out)
    out = cons("  .summary.pass { background: #e8f5e9; color: #1b5e20; border: 1px solid #c8e6c9; }" out)
    out = cons("  h3 { font-size: 112%; margin: 18px 0 8px 0; border-bottom: 1px solid #ddd; padding-bottom: 4px; }" out)
    out = cons("  h4 { font-size: 100%; margin: 12px 0 6px 0; color: #444; }" out)
    out = cons("  table { border-collapse: collapse; width: 100%; margin-bottom: 10px; }" out)
    out = cons("  th, td { text-align: left; padding: 6px 10px; border: 1px solid #e0e0e0; }" out)
    out = cons("  th { background: #f5f5f5; }" out)
    out = cons("  .mono { font-family: Consolas, monospace; }" out)
    out = cons("  .badge { display: inline-block; padding: 2px 7px; border-radius: 3px; font-weight: 600; font-size: 85%; }" out)
    out = cons("  .err  { background: #fdecea; color: #b71c1c; }" out)
    out = cons("  .warn { background: #fff8e1; color: #e65100; }" out)
    out = cons("  .pass { background: #e8f5e9; color: #1b5e20; }" out)
    out = cons("  a { color: #1565c0; text-decoration: none; font-family: Consolas, monospace; }" out)
    out = cons("  a:hover { text-decoration: underline; }" out)
    out = cons("</style>" out)
    out = cons("</head>" out)
    out = cons("<body>" out)
    out = cons(sprintf(nil "<h2>AB-Consult Assembly Drawing Check: %s</h2>" _abcAsmEscapeHtml(designName)) out)
    out = cons(sprintf(nil "<div class=\"meta\">Geometry: %s<br>RefDes: %s<br>Tip: Click any RefDes/Owner or (X Y) coordinate to zoom to that location.</div>"
      _abcAsmEscapeHtml(if( geomLayers then buildString(geomLayers ", ") else "(none found)" ))
      _abcAsmEscapeHtml(if( refdesLayers then buildString(refdesLayers ", ") else "(none found)" ))) out)
    out = cons(sprintf(nil "<div class=\"summary %s\">Summary: %d error(s), %d warning(s) &rarr; %s</div>"
      (if allOk then "pass" else "fail") totalErrors totalWarnings (if allOk then "PASSED" else "FAILED")) out)

    out = cons(sprintf(nil "<h3>[1/4] Assembly Line Widths (target %.3f mm &plusmn; %.3f mm)</h3>" targetMm tolMm) out)
    if( null(lineErrors) then
      out = cons(sprintf(nil "<p><span class=\"badge pass\">PASS</span> All %d line(s) are within %.3f mm &plusmn; %.3f mm.</p>" lineCount targetMm tolMm) out)
    else
      out = _abcAsmAppendHtmlTable(out lineErrors "ERROR" "err" t "Width")
    )

    out = cons("<h3>[2/4] Assembly Shapes (none allowed)</h3>" out)
    if( null(shapeErrors) then
      out = cons("<p><span class=\"badge pass\">PASS</span> 0 shapes found.</p>" out)
    else
      out = _abcAsmAppendHtmlTable(out shapeErrors "ERROR" "err" t "")
    )

    out = cons("<h3>[3/4] Assembly RefDes Text Blocks (name must start with 'ASM_')</h3>" out)
    if( null(textBlockErrors) then
      out = cons(sprintf(nil "<p><span class=\"badge pass\">PASS</span> All %d RefDes use ASM_* text blocks.</p>" refdesCount) out)
    else
      out = _abcAsmAppendHtmlTable(out textBlockErrors "ERROR" "err" nil "Text Block")
    )

    out = cons("<h3>[4/4] Assembly RefDes Rotations (Top: 0..90&deg; OK, &gt;90..135&deg; / 315..360&deg; WARN; Bot: 270..360&deg;/0&deg; OK, 225..&lt;270&deg; / &gt;0..45&deg; WARN)</h3>" out)
    if( null(rotErrors) && null(rotWarnings) then
      out = cons(sprintf(nil "<p><span class=\"badge pass\">PASS</span> All %d RefDes rotations OK (0 warnings, 0 errors).</p>" refdesCount) out)
    else
      when( rotErrors
        out = _abcAsmAppendHtmlTable(out rotErrors "ERROR" "err" nil "Rotation")
      )
      when( rotWarnings
        out = _abcAsmAppendHtmlTable(out rotWarnings "WARN" "warn" nil "Rotation")
      )
    )

    out = cons("</body>" out)
    out = cons("</HTML>" out)
    reverse(out)
  )
)

procedure( _abcAsmOpenReportWindow(designName htmlLines)
  let( (tempBase safeName reportPath p)
    tempBase = _abcTrim(getShellEnvVar("TEMP"))
    when( tempBase == ""
      tempBase = _abcTrim(getShellEnvVar("TMP"))
    )
    when( tempBase == ""
      tempBase = _abcGetBrdDir()
    )
    safeName = pcreReplace(pcreCompile("[^A-Za-z0-9._-]") (if stringp(designName) then designName else "design") "_" 0)
    reportPath = _abcJoinPath(tempBase sprintf(nil "abc_assembly_check_%s_%s.html" safeName symbolToString(gensym('r))))
    p = outfile(reportPath "w")
    if( p then
      unwindProtect(
        foreach( line htmlLines
          fprintf(p "%s\n" line)
        )
        close(p)
      )
      axlUIViewFileCreate(reportPath sprintf(nil "Assembly Drawing Check - %s" designName) t)
    else
      axlMsgPut("AB-Consult Warning: could not write report file %s." reportPath)
      nil
    )
  )
)

procedure( _abcAsmBBoxCenter(bBox)
  let( (ll ur)
    if( bBox && listp(bBox) && listp(car(bBox)) && listp(cadr(bBox)) then
      ll = car(bBox)
      ur = cadr(bBox)
      if( numberp(car(ll)) && numberp(cadr(ll)) && numberp(car(ur)) && numberp(cadr(ur)) then
        list((float(car(ll)) + float(car(ur))) / 2.0 (float(cadr(ll)) + float(cadr(ur))) / 2.0)
      else
        nil
      )
    else
      nil
    )
  )
)

procedure( _abcAsmNormalizeAngle(rotDeg)
  let( (r)
    r = if( numberp(rotDeg) then float(rotDeg) else 0.0 )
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

procedure( _abcAsmClassifyRotation(rotDeg isBottom)
  let( (r eps)
    r = _abcAsmNormalizeAngle(rotDeg)
    eps = _abcAsmAngleEpsDeg
    if( isBottom then
      cond(
        (r <= eps || r >= (270.0 - eps) 'ok)
        ((r >= (225.0 - eps) && r < (270.0 - eps)) || (r > eps && r <= (45.0 + eps)) 'warn)
        (t 'error)
      )
    else
      cond(
        (r <= (90.0 + eps) 'ok)
        ((r > (90.0 + eps) && r <= (135.0 + eps)) || r >= (315.0 - eps) 'warn)
        (t 'error)
      )
    )
  )
)

procedure( _abcAsmResolveTextBlockName(tbStr cacheTbl)
  let( (key cached param tbName tbNum res)
    key = _abcTrim(tbStr)
    if( key == "" then
      ""
    else
      cached = cacheTbl[key]
      if( stringp(cached) then
        cached
      else
        tbName = ""
        param = axlGetParam(strcat("paramTextBlock:" key))
        when( param && stringp(param->userDefined)
          tbName = _abcTrim(param->userDefined)
        )
        when( tbName == "" && isCallable('axlDBTextBlockGetName)
          tbNum = _abcParseInt(key)
          when( fixp(tbNum)
            res = errset(axlDBTextBlockGetName(tbNum) nil)
            when( res && stringp(car(res))
              tbName = _abcTrim(car(res))
            )
          )
        )
        cacheTbl[key] = tbName
        tbName
      )
    )
  )
)

procedure( _abcAsmIsValidTextBlockName(tbName)
  stringp(tbName) && strlen(tbName) >= 4 && substring(upperCase(tbName) 1 4) == "ASM_"
)

procedure( _abcAsmSideRank(layerName)
  let( (u)
    u = upperCase(_abcTrim(layerName))
    cond(
      (pcreMatchp("_TOP$" u) 0)
      (pcreMatchp("_BOTTOM$" u) 1)
      (t 2)
    )
  )
)

procedure( _abcAsmSideHeading(rank)
  cond(
    (rank == 0 "TOP")
    (rank == 1 "BOTTOM")
    (t "BOARD / OTHER")
  )
)

procedure( _abcAsmEntryLessP(a b)
  let( (ra rb ka kb la lb)
    ra = car(a)
    rb = car(b)
    if( ra != rb then
      ra < rb
    else
      ka = cadr(a)
      kb = cadr(b)
      if( ka != kb then
        _abcNatLessP(ka kb)
      else
        la = caddr(a)
        lb = caddr(b)
        if( la != lb then
          _abcNatLessP(la lb)
        else
          _abcNatLessP(cadddr(a) cadddr(b))
        )
      )
    )
  )
)

procedure( _abcAsmSortEntries(entries)
  let( (copied)
    copied = copy(entries)
    if( length(copied) <= 1 then
      copied
    else
      sort(copied '_abcAsmEntryLessP)
    )
  )
)

procedure( _abcAsmAppendGroupedEntries(reportLines entries linePrefix)
  let( (bucketList bucket rank cnt)
    foreach( rank '(0 1 2)
      bucket = nil
      foreach( e entries
        when( car(e) == rank
          bucket = cons(e bucket)
        )
      )
      when( bucket
        bucket = reverse(bucket)
        cnt = length(bucket)
        reportLines = cons(sprintf(nil "    -- %s (%d) --" _abcAsmSideHeading(rank) cnt) reportLines)
        foreach( e bucket
          reportLines = cons(strcat(linePrefix cadddr(e)) reportLines)
        )
      )
    )
    reportLines
  )
)

procedure( _abcAsmFormatUniqueWidths(widthList)
  let( (strs seen s)
    strs = nil
    seen = makeTable("wSeen" nil)
    foreach( w widthList
      s = sprintf(nil "%.3f mm" float(w))
      unless( seen[s]
        seen[s] = t
        strs = cons(s strs)
      )
    )
    buildString(_abcSortNat(reverse(strs)) ", ")
  )
)

procedure( abcAssemblyCheckRun(@key (interactive nil))
  let( (design designName geomLayers refdesLayers geomLayerSet refdesLayerSet
        unitPerMm targetMm tolMm epsMm
        geomObjs refdesObjs
        lineCount badLineCount lineErrors
        shapeErrors
        refdesCount tbCache textBlockErrors
        rotWarnings rotErrors
        layUpper owner badWidths firstBadXy seg wDu wMm xy
        isBottom sideStr refLabel tbStr tbName tbDesc rotNorm rotStatus
        reportLines htmlLines errList warnList totalErrors totalWarnings allOk details)
    design = axlDBGetDesign()
    if( !design then
      axlMsgPut("AB-Consult Error: no active design open for Assembly Drawing Check.")
      _abcRecordLastResult("assembly_check" nil ?errors list("No active design open."))
      nil
    else
      ; Refresh cached DB state before read-only inspection
      axlDBRefreshId(nil)
      design = axlDBGetDesign()
      designName = _abcGetDesignName()

      geomLayers = _abcAsmCollectGeomLayers()
      refdesLayers = _abcAsmCollectRefdesLayers()

      geomLayerSet = makeTable("geomLayers" nil)
      foreach( lay geomLayers
        geomLayerSet[upperCase(lay)] = t
      )
      refdesLayerSet = makeTable("refdesLayers" nil)
      foreach( lay refdesLayers
        refdesLayerSet[upperCase(lay)] = t
      )

      unitPerMm = float(axlMKSConvert(1.0 "mm"))
      when( !numberp(unitPerMm) || unitPerMm <= 0.0
        unitPerMm = 1.0
      )
      targetMm = _abcAsmTargetLineWidthMm
      tolMm    = _abcAsmLineWidthTolMm
      epsMm    = 0.00001

      geomObjs = nil
      refdesObjs = nil

      _abcWithSavedState(lambda( ()
        when( geomLayers
          axlVisibleDesign(nil)
          foreach( lay geomLayers
            axlVisibleLayer(lay t)
          )
          axlClearSelSet()
          axlSetFindFilter(
            ?enabled '("NOALL" "LINES" "SHAPES")
            ?onButtons '("NOALL" "LINES" "SHAPES")
          )
          axlAddSelectAll()
          geomObjs = axlGetSelSet()
          axlClearSelSet()
        )
        when( refdesLayers
          axlVisibleDesign(nil)
          foreach( lay refdesLayers
            axlVisibleLayer(lay t)
          )
          axlClearSelSet()
          axlSetFindFilter(
            ?enabled '("NOALL" "TEXT")
            ?onButtons '("NOALL" "TEXT")
          )
          axlAddSelectAll()
          refdesObjs = axlGetSelSet()
          axlClearSelSet()
        )
      ))

      ; 1 & 2. Check lines (0.1 mm +/- 0.005 mm) and shapes (none allowed)
      lineCount = 0
      badLineCount = 0
      lineErrors = nil
      shapeErrors = nil

      foreach( obj geomObjs
        when( obj && stringp(obj->layer)
          layUpper = upperCase(obj->layer)
          when( geomLayerSet[layUpper]
            owner = _abcAsmOwnerLabel(obj)
            cond(
              (obj->objType == "path"
                lineCount++
                badWidths = nil
                firstBadXy = nil
                foreach( seg obj->segments
                  wDu = if( numberp(seg->width) then float(seg->width) else 0.0 )
                  wMm = wDu / unitPerMm
                  when( abs(wMm - targetMm) > (tolMm + epsMm)
                    badWidths = cons(wMm badWidths)
                    unless( firstBadXy
                      when( seg->startEnd && listp(seg->startEnd)
                        firstBadXy = car(seg->startEnd)
                      )
                    )
                  )
                )
                when( badWidths
                  badLineCount++
                  unless( firstBadXy
                    firstBadXy = _abcAsmBBoxCenter(obj->bBox)
                  )
                  lineErrors = cons(
                    list(
                      _abcAsmSideRank(obj->layer)
                      owner
                      obj->layer
                      sprintf(nil "%s | %s | width=%s | %s"
                        obj->layer owner _abcAsmFormatUniqueWidths(badWidths) _abcAsmFormatXY(firstBadXy))
                      _abcAsmFormatUniqueWidths(badWidths)
                      firstBadXy
                    )
                    lineErrors
                  )
                )
              )
              (obj->objType == "shape"
                xy = _abcAsmBBoxCenter(obj->bBox)
                shapeErrors = cons(
                  list(
                    _abcAsmSideRank(obj->layer)
                    owner
                    obj->layer
                    sprintf(nil "%s | %s | %s" obj->layer owner _abcAsmFormatXY(xy))
                    ""
                    xy
                  )
                  shapeErrors
                )
              )
            )
          )
        )
      )

      ; 3 & 4. Check RefDes text blocks (ASM_*) and rotations
      refdesCount = 0
      tbCache = makeTable("tbNameCache" nil)
      textBlockErrors = nil
      rotWarnings = nil
      rotErrors = nil

      foreach( txt refdesObjs
        when( txt && txt->objType == "text" && stringp(txt->layer)
          layUpper = upperCase(txt->layer)
          when( refdesLayerSet[layUpper]
            refdesCount++
            isBottom = (layUpper == "REF DES/ASSEMBLY_BOTTOM")
            sideStr = if( isBottom then "BOTTOM" else "TOP" )
            refLabel = _abcTrim(txt->text)
            when( refLabel == ""
              refLabel = _abcAsmOwnerLabel(txt)
            )
            xy = txt->xy

            ; Rule 3: Text block name must start with ASM_ (case-insensitive)
            tbStr = _abcTrim(txt->textBlock)
            tbName = _abcAsmResolveTextBlockName(tbStr tbCache)
            unless( _abcAsmIsValidTextBlockName(tbName)
              tbDesc = if( tbName != "" then
                sprintf(nil "block #%s (\"%s\")" tbStr tbName)
              else
                sprintf(nil "block #%s (unnamed)" tbStr)
              )
              textBlockErrors = cons(
                list(
                  (if isBottom then 1 else 0)
                  refLabel
                  txt->layer
                  sprintf(nil "%s (%s) | %s | %s" refLabel sideStr tbDesc _abcAsmFormatXY(xy))
                  tbDesc
                  xy
                )
                textBlockErrors
              )
            )

            ; Rule 4: Rotation check
            rotNorm = _abcAsmNormalizeAngle(txt->rotation)
            rotStatus = _abcAsmClassifyRotation(rotNorm isBottom)
            cond(
              (rotStatus == 'warn
                rotWarnings = cons(
                  list(
                    (if isBottom then 1 else 0)
                    refLabel
                    txt->layer
                    sprintf(nil "%s (%s) | rot=%.1f deg | %s" refLabel sideStr rotNorm _abcAsmFormatXY(xy))
                    sprintf(nil "%.1f deg" rotNorm)
                    xy
                  )
                  rotWarnings
                )
              )
              (rotStatus == 'error
                rotErrors = cons(
                  list(
                    (if isBottom then 1 else 0)
                    refLabel
                    txt->layer
                    sprintf(nil "%s (%s) | rot=%.1f deg | %s" refLabel sideStr rotNorm _abcAsmFormatXY(xy))
                    sprintf(nil "%.1f deg" rotNorm)
                    xy
                  )
                  rotErrors
                )
              )
            )
          )
        )
      )

      lineErrors      = _abcAsmSortEntries(lineErrors)
      shapeErrors     = _abcAsmSortEntries(shapeErrors)
      textBlockErrors = _abcAsmSortEntries(textBlockErrors)
      rotWarnings     = _abcAsmSortEntries(rotWarnings)
      rotErrors       = _abcAsmSortEntries(rotErrors)

      totalErrors = length(lineErrors) + length(shapeErrors) + length(textBlockErrors) + length(rotErrors)
      totalWarnings = length(rotWarnings)
      allOk = (totalErrors == 0)

      ; Build report lines once (space-separated (X Y) coordinates are clickable in axlUIViewFileCreate)
      reportLines = nil
      reportLines = cons("===========================================================================" reportLines)
      reportLines = cons(sprintf(nil "AB-Consult Assembly Drawing Check: %s" designName) reportLines)
      reportLines = cons("Tip: Click any (X Y) coordinate in the report window to zoom to that location." reportLines)
      reportLines = cons("===========================================================================" reportLines)
      reportLines = cons("Checked layers:" reportLines)
      reportLines = cons(sprintf(nil "  Geometry: %s" (if geomLayers then buildString(geomLayers ", ") else "(none found)")) reportLines)
      reportLines = cons(sprintf(nil "  RefDes:   %s" (if refdesLayers then buildString(refdesLayers ", ") else "(none found)")) reportLines)
      reportLines = cons("---------------------------------------------------------------------------" reportLines)

      reportLines = cons(sprintf(nil "[1/4] Assembly Line Widths (target %.3f mm +/- %.3f mm):" targetMm tolMm) reportLines)
      if( null(lineErrors) then
        reportLines = cons(sprintf(nil "  [PASS] All %d line(s) are within %.3f mm +/- %.3f mm." lineCount targetMm tolMm) reportLines)
      else
        reportLines = cons(sprintf(nil "  [ERROR] %d of %d line(s) out of spec:" badLineCount lineCount) reportLines)
        reportLines = _abcAsmAppendGroupedEntries(reportLines lineErrors "    ERROR  [LINE]   ")
      )

      reportLines = cons("[2/4] Assembly Shapes (none allowed):" reportLines)
      if( null(shapeErrors) then
        reportLines = cons("  [PASS] 0 shapes found." reportLines)
      else
        reportLines = cons(sprintf(nil "  [ERROR] %d shape(s) found:" length(shapeErrors)) reportLines)
        reportLines = _abcAsmAppendGroupedEntries(reportLines shapeErrors "    ERROR  [SHAPE]  ")
      )

      reportLines = cons("[3/4] Assembly RefDes Text Blocks (name must start with 'ASM_'):" reportLines)
      if( null(textBlockErrors) then
        reportLines = cons(sprintf(nil "  [PASS] All %d RefDes use ASM_* text blocks." refdesCount) reportLines)
      else
        reportLines = cons(sprintf(nil "  [ERROR] %d of %d RefDes use non-ASM_* text blocks:" length(textBlockErrors) refdesCount) reportLines)
        reportLines = _abcAsmAppendGroupedEntries(reportLines textBlockErrors "    ERROR  [TEXT]   ")
      )

      reportLines = cons("[4/4] Assembly RefDes Rotations (Top: 0..90 OK, >90..135 / 315..360 WARN; Bot: 270..360/0 OK, 225..<270 / >0..45 WARN):" reportLines)
      if( null(rotWarnings) && null(rotErrors) then
        reportLines = cons(sprintf(nil "  [PASS] All %d RefDes rotations OK (0 warnings, 0 errors)." refdesCount) reportLines)
      else
        reportLines = cons(sprintf(nil "  [%s] %d error(s), %d warning(s) across %d RefDes:"
          (if rotErrors then "ERROR" else "WARN")
          length(rotErrors) length(rotWarnings) refdesCount) reportLines)
        when( rotErrors
          reportLines = _abcAsmAppendGroupedEntries(reportLines rotErrors "    ERROR  [ROT]    ")
        )
        when( rotWarnings
          reportLines = _abcAsmAppendGroupedEntries(reportLines rotWarnings "    WARN   [ROT]    ")
        )
      )

      reportLines = cons("---------------------------------------------------------------------------" reportLines)
      reportLines = cons(sprintf(nil "Summary: %d error(s), %d warning(s) -> %s"
        totalErrors totalWarnings (if allOk then "PASSED" else "FAILED")) reportLines)
      reportLines = cons("===========================================================================" reportLines)
      reportLines = reverse(reportLines)

      ; Always print to console
      foreach( line reportLines
        axlMsgPut("%s" line)
      )

      ; In interactive mode, also open native HTML report window (axlUIViewFileCreate)
      when( interactive
        htmlLines = _abcAsmBuildHtmlReport(
          designName geomLayers refdesLayers
          lineCount lineErrors shapeErrors
          refdesCount textBlockErrors
          rotErrors rotWarnings
          targetMm tolMm totalErrors totalWarnings allOk
        )
        _abcAsmOpenReportWindow(designName htmlLines)
      )

      errList = nil
      foreach( e lineErrors
        errList = cons(strcat("[LINE] " cadddr(e)) errList)
      )
      foreach( e shapeErrors
        errList = cons(strcat("[SHAPE] " cadddr(e)) errList)
      )
      foreach( e textBlockErrors
        errList = cons(strcat("[TEXT] " cadddr(e)) errList)
      )
      foreach( e rotErrors
        errList = cons(strcat("[ROT] " cadddr(e)) errList)
      )
      errList = reverse(errList)

      warnList = nil
      foreach( e rotWarnings
        warnList = cons(strcat("[ROT] " cadddr(e)) warnList)
      )
      warnList = reverse(warnList)

      details = list(nil
        'geomLayers geomLayers
        'refdesLayers refdesLayers
        'lineCount lineCount
        'lineErrorCount length(lineErrors)
        'shapeErrorCount length(shapeErrors)
        'refdesCount refdesCount
        'textBlockErrorCount length(textBlockErrors)
        'rotWarnCount length(rotWarnings)
        'rotErrorCount length(rotErrors)
        'errorCount totalErrors
        'warningCount totalWarnings
      )

      _abcRecordLastResult(
        "assembly_check"
        allOk
        ?errors errList
        ?warnings warnList
        ?details details
      )
      allOk
    )
  )
)

procedure( abcAssemblyCheckCmd(@rest args)
  let( (errMsg)
    cond(
      (null(args)
        abcAssemblyCheckRun(?interactive t)
      )
      (length(args) == 1 && _abcIsBatchModeArg(car(args))
        abcAssemblyCheckRun(?interactive nil)
      )
      (t
        errMsg = sprintf(nil "Invalid arguments %L (use no args or 'batch')." args)
        axlMsgPut("AB-Consult Error: %s" errMsg)
        _abcRecordLastResult("assembly_check" nil ?errors list(errMsg))
        nil
      )
    )
  )
)

axlCmdRegister("abc_assembly_check" 'abcAssemblyCheckCmd ?cmdType "general")
