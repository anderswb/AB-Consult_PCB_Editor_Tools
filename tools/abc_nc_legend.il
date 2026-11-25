;=============================================================================
; AB-Consult - Drill / Route Legend Tool for Cadence PCB Editor 23.1
; Generates or updates native NC Drill and NC Slot (Route) legends via
; Cadence's built-in `ncdrill legend` engine with standardized, code-locked
; settings and automatic template (.dlt) resolution.
;=============================================================================

;-----------------------------------------------------------------------------
; Unit Mapping & Template Resolution
;-----------------------------------------------------------------------------

procedure( _abcNcLegUnitInfo(unitStr)
  let( (u)
    u = lowerCase(_abcTrim(unitStr))
    cond(
      (u == "millimeters" list("Millimeter" "default-mm.dlt" "millimeters"))
      (u == "inches"      list("Inch"       "default-in.dlt" "inches"))
      (u == "mils"        list("Mils"       "default-mil.dlt" "mils"))
      (u == "centimeters" list("Centimeter" "default-cm.dlt" "centimeters"))
      (u == "microns"     list("Microns"    "default-um.dlt" "microns"))
      (t                  list("Millimeter" "default-mm.dlt" "millimeters"))
    )
  )
)

procedure( _abcNcLegGetCdsRoot()
  let( (root)
    root = _abcGetEnvString("CDSROOT")
    unless( root
      root = _abcTrim(getShellEnvVar("CDSROOT"))
      when( root == ""
        root = nil
      )
    )
    if( root then _abcStripTrailingSlash(root) else nil )
  )
)

procedure( _abcNcLegResolveTemplate(templateFile brdDir unitStr)
  let( (explicitPath resolved uInfo defaultName brdCand pkgCand cdsRoot cdsCand)
    explicitPath = _abcTrim(templateFile)
    if( explicitPath != "" then
      resolved = _abcResolvePath(explicitPath brdDir)
      if( isFile(resolved) then
        list(resolved nil)
      else
        list(nil sprintf(nil "AB-Consult Drill / Route Legend Error: template file not found: %s" resolved))
      )
    else
      brdCand = _abcJoinPath(brdDir "drill_legend.dlt")
      pkgCand = _abcJoinPath(_abcGetPackageRoot() "config/drill_legend.dlt")
      uInfo = _abcNcLegUnitInfo(unitStr)
      defaultName = cadr(uInfo)
      cdsRoot = _abcNcLegGetCdsRoot()
      cdsCand = if( cdsRoot then _abcJoinPath(cdsRoot strcat("share/pcb/text/nclegend/" defaultName)) else nil )
      cond(
        (isFile(brdCand)
          list(brdCand nil)
        )
        (isFile(pkgCand)
          list(pkgCand nil)
        )
        (cdsCand && isFile(cdsCand)
          list(cdsCand nil)
        )
        (t
          list(nil sprintf(nil
            "AB-Consult Drill / Route Legend Error: could not locate a drill legend template (.dlt); checked '%s', '%s', and '%s'."
            brdCand pkgCand (if cdsCand then cdsCand else "<CDSROOT>/share/pcb/text/nclegend/default-*.dlt")))
        )
      )
    )
  )
)

;-----------------------------------------------------------------------------
; Board Inspection Helpers
;-----------------------------------------------------------------------------

procedure( _abcNcLegGetSubclasses()
  let( (grp out m)
    grp = axlGetParam("paramLayerGroup:MANUFACTURING")
    out = nil
    when( grp && grp->groupMembers
      foreach( m grp->groupMembers
        when( stringp(m) && pcreMatchp("^NCLEGEND" upperCase(m))
          out = cons(m out)
        )
      )
    )
    _abcSortNat(reverse(out))
  )
)

procedure( _abcNcLegIsSlotSubclass(subName)
  stringp(subName) && pcreMatchp("^NCLEGEND-SLOTS" upperCase(subName))
)

procedure( _abcNcLegGetLegendGroups(design)
  let( (out g)
    out = nil
    when( design && design->groups
      foreach( g design->groups
        when( g && stringp(g->type) && g->type == "DB_DRILL_LEGEND"
          out = cons(g out)
        )
      )
    )
    reverse(out)
  )
)

procedure( _abcNcLegSubclassHasGraphics(subName)
  let( (lay objs)
    lay = strcat("MANUFACTURING/" subName)
    if( !axlIsLayer(lay) then
      nil
    else
      axlVisibleDesign(nil)
      axlVisibleLayer(lay t)
      axlClearSelSet()
      axlSetFindFilter(
        ?enabled '("NOALL" "TEXT" "LINES" "SHAPES" "FIGURES" "GROUPS")
        ?onButtons '("NOALL" "TEXT" "LINES" "SHAPES" "FIGURES" "GROUPS")
      )
      axlAddSelectAll()
      objs = axlGetSelSet()
      axlClearSelSet()
      if( objs && length(objs) > 0 then t else nil )
    )
  )
)

procedure( _abcNcLegGetPopulatedSubclasses()
  let( (subs out sub)
    subs = _abcNcLegGetSubclasses()
    out = nil
    foreach( sub subs
      when( _abcNcLegSubclassHasGraphics(sub)
        out = cons(sub out)
      )
    )
    reverse(out)
  )
)

procedure( _abcNcLegHasExistingLegend(design)
  let( (found)
    found = if( _abcNcLegGetLegendGroups(design) then t else nil )
    unless( found
      when( _abcNcLegGetPopulatedSubclasses()
        found = t
      )
    )
    found
  )
)

procedure( _abcNcLegBuildEtchIndexMap()
  let( (etchLayers tbl idx lay)
    etchLayers = _abcGetEtchLayers()
    tbl = makeTable("abcNcLegEtchIdx" nil)
    idx = 1
    foreach( lay etchLayers
      when( stringp(lay)
        tbl[upperCase(_abcTrim(lay))] = idx
      )
      idx++
    )
    list(tbl length(etchLayers))
  )
)

procedure( _abcNcLegNormalizeEtchName(rawName)
  let( (u)
    u = upperCase(_abcTrim(rawName))
    if( strlen(u) > 5 && substring(u 1 5) == "ETCH/" then
      substring(u 6 (strlen(u) - 5))
    else
      u
    )
  )
)

procedure( _abcNcLegPadPairKey(padObj etchIdxTbl etchCount)
  let( (se s1 s2 i1 i2 lo hi)
    se = (and padObj padObj->startEnd)
    when( se && listp(se) && length(se) >= 2 && stringp(car(se)) && stringp(cadr(se))
      s1 = _abcNcLegNormalizeEtchName(car(se))
      s2 = _abcNcLegNormalizeEtchName(cadr(se))
      i1 = etchIdxTbl[s1]
      i2 = etchIdxTbl[s2]
    )
    if( fixp(i1) && fixp(i2) then
      lo = min(i1 i2)
      hi = max(i1 i2)
      sprintf(nil "%d-%d" lo hi)
    else
      if( fixp(etchCount) && etchCount >= 2 then
        sprintf(nil "1-%d" etchCount)
      else
        "1-2"
      )
    )
  )
)

procedure( _abcNcLegPadHasSlot(padObj)
  let( (pdef ht)
    pdef = (and padObj padObj->definition)
    ht = (and pdef pdef->holeType)
    when( !ht && pdef && pdef->definition
      ht = pdef->definition->holeType
    )
    (stringp(ht) && pcreMatchp("slot" lowerCase(ht)))
  )
)

procedure( _abcNcLegPadHasDrill(padObj)
  let( (def padDef)
    if( padObj && padObj->isThrough then
      t
    else
      def = (and padObj padObj->definition)
      padDef = if( def && def->definition then def->definition else def )
      if( padDef && (
            (numberp(padDef->drillDiameter) && padDef->drillDiameter > 0) ||
            (numberp(padDef->drillSizeWidth) && padDef->drillSizeWidth > 0) ||
            (numberp(padDef->drillSizeHeight) && padDef->drillSizeHeight > 0)) then
        t
      else
        nil
      )
    )
  )
)

procedure( _abcNcLegScanBoardHoles(design)
  let( (etchInfo etchIdxTbl etchCount drillPairs slotPairs
        sym pin net br ch vias v pairKey drillList slotList k)
    etchInfo = _abcNcLegBuildEtchIndexMap()
    etchIdxTbl = car(etchInfo)
    etchCount = cadr(etchInfo)
    drillPairs = makeTable("abcNcLegDrillPairs" nil)
    slotPairs = makeTable("abcNcLegSlotPairs" nil)

    when( design && design->symbols
      foreach( sym design->symbols
        when( sym && sym->pins
          foreach( pin sym->pins
            cond(
              (_abcNcLegPadHasSlot(pin)
                pairKey = _abcNcLegPadPairKey(pin etchIdxTbl etchCount)
                slotPairs[pairKey] = t
              )
              (_abcNcLegPadHasDrill(pin)
                pairKey = _abcNcLegPadPairKey(pin etchIdxTbl etchCount)
                drillPairs[pairKey] = t
              )
            )
          )
        )
      )
    )
    when( design && design->nets
      foreach( net design->nets
        when( net && net->branches
          foreach( br net->branches
            when( br && br->children
              foreach( ch br->children
                when( ch && ch->objType == "via"
                  pairKey = _abcNcLegPadPairKey(ch etchIdxTbl etchCount)
                  if( _abcNcLegPadHasSlot(ch) then
                    slotPairs[pairKey] = t
                  else
                    drillPairs[pairKey] = t
                  )
                )
              )
            )
          )
        )
      )
    )
    ; Also catch unassigned/dummy vias not attached to any net
    axlVisibleDesign(t)
    axlClearSelSet()
    axlSetFindFilter(?enabled '("NOALL" "VIAS") ?onButtons '("NOALL" "VIAS"))
    axlAddSelectAll()
    vias = axlGetSelSet()
    axlClearSelSet()
    foreach( v vias
      pairKey = _abcNcLegPadPairKey(v etchIdxTbl etchCount)
      if( _abcNcLegPadHasSlot(v) then
        slotPairs[pairKey] = t
      else
        drillPairs[pairKey] = t
      )
    )

    drillList = nil
    foreach( k drillPairs
      drillList = cons(k drillList)
    )
    slotList = nil
    foreach( k slotPairs
      slotList = cons(k slotList)
    )
    list(_abcSortNat(drillList) _abcSortNat(slotList))
  )
)

procedure( _abcNcLegExtractPairFromName(nameStr sepChar)
  let( (u parts n)
    u = upperCase(_abcTrim(nameStr))
    parts = parseString(u sepChar)
    n = length(parts)
    if( n >= 2 && pcreMatchp("^[0-9]+$" nth((n - 2) parts)) && pcreMatchp("^[0-9]+$" nth((n - 1) parts)) then
      sprintf(nil "%s-%s" nth((n - 2) parts) nth((n - 1) parts))
    else
      nil
    )
  )
)

procedure( _abcNcLegAllExpectedExist(design drillPairList slotPairList)
  let( (existing grps g pKey subs sub allOk k)
    existing = makeTable("abcNcLegExistingKeys" nil)
    grps = _abcNcLegGetLegendGroups(design)
    foreach( g grps
      when( stringp(g->name)
        pKey = _abcNcLegExtractPairFromName(g->name "_")
        when( pKey
          if( pcreMatchp("SLOTS" upperCase(g->name)) then
            existing[strcat("SLOTS:" pKey)] = t
          else
            existing[pKey] = t
          )
        )
      )
    )
    subs = _abcNcLegGetPopulatedSubclasses()
    foreach( sub subs
      pKey = _abcNcLegExtractPairFromName(sub "-")
      when( pKey
        if( _abcNcLegIsSlotSubclass(sub) then
          existing[strcat("SLOTS:" pKey)] = t
        else
          existing[pKey] = t
        )
      )
    )
    allOk = t
    foreach( k drillPairList
      unless( existing[k]
        allOk = nil
      )
    )
    foreach( k slotPairList
      unless( existing[strcat("SLOTS:" k)]
        allOk = nil
      )
    )
    allOk
  )
)

procedure( _abcNcLegValidatePosition(pos)
  listp(pos) && length(pos) == 2 && numberp(car(pos)) && numberp(cadr(pos))
)

procedure( _abcNcLegComputeAutoPosition()
  let( (layers lay objs obj bb minX minY maxY gap found px py
        extents exMinX exMinY exMaxX exMaxY safeH safeW)
    layers = '("BOARD GEOMETRY/DESIGN_OUTLINE" "BOARD GEOMETRY/OUTLINE")
    found = nil
    minX = nil
    minY = nil
    maxY = nil
    foreach( lay layers
      unless( found
        when( axlIsLayer(lay)
          axlVisibleDesign(nil)
          axlVisibleLayer(lay t)
          axlClearSelSet()
          axlSetFindFilter(
            ?enabled '("NOALL" "SHAPES" "LINES")
            ?onButtons '("NOALL" "SHAPES" "LINES")
          )
          axlAddSelectAll()
          objs = axlGetSelSet()
          axlClearSelSet()
          foreach( obj objs
            bb = obj->bBox
            when( bb && listp(bb) && listp(car(bb)) && listp(cadr(bb))
              let( (x1 y1 x2 y2 loX loY hiY)
                x1 = car(car(bb))
                y1 = cadr(car(bb))
                x2 = car(cadr(bb))
                y2 = cadr(cadr(bb))
                when( numberp(x1) && numberp(y1) && numberp(x2) && numberp(y2)
                  loX = min(x1 x2)
                  loY = min(y1 y2)
                  hiY = max(y1 y2)
                  minX = if( minX then min(minX loX) else loX )
                  minY = if( minY then min(minY loY) else loY )
                  maxY = if( maxY then max(maxY hiY) else hiY )
                  found = t
                )
              )
            )
          )
        )
      )
    )
    gap = axlMKSConvert(10.0 "mm")
    unless( numberp(gap)
      gap = 10.0
    )
    if( found && numberp(minX) && numberp(minY) then
      px = float(minX)
      py = float(minY - gap)
    else
      px = 0.0
      py = 0.0
    )
    ; Clamp inside design extents if the lower Y-extent is too tight for a legend below the board
    extents = if( isCallable('axlDBGetDesignExtents) then axlDBGetDesignExtents() else nil )
    when( extents && listp(car(extents)) && listp(cadr(extents))
      exMinX = car(car(extents))
      exMinY = cadr(car(extents))
      exMaxX = car(cadr(extents))
      exMaxY = cadr(cadr(extents))
      when( numberp(exMinX) && numberp(exMinY) && numberp(exMaxX) && numberp(exMaxY)
        safeH = axlMKSConvert(150.0 "mm")
        safeW = axlMKSConvert(80.0 "mm")
        when( (py - exMinY) < safeH
          py = float(exMaxY - gap)
        )
        when( px < (exMinX + gap)
          px = float(exMinX + gap)
        )
        when( (exMaxX - px) < safeW
          px = float(max(exMinX + gap (exMaxX - safeW)))
        )
      )
    )
    list(px py)
  )
)

;-----------------------------------------------------------------------------
; Native ncdrill legend Invocation
;-----------------------------------------------------------------------------

procedure( _abcNcLegBuildShellCmd(templatePath formUnitLabel @optional (pickPos nil))
  let( (safeTpl cavityClause pickClause)
    safeTpl = _abcReplaceToken(axlOSSlash(templatePath) "\"" "\\\"")
    cavityClause = if( axlGetVariable("_ALLEGRO_MINI_OK") then " FORM nc_drilllegend cavity_legends NO;" else "" )
    pickClause = if( _abcNcLegValidatePosition(pickPos) then
      sprintf(nil "; pick %.4f %.4f" float(car(pickPos)) float(cadr(pickPos)))
    else
      ""
    )
    sprintf(nil
      "ncdrill legend; setwindow form.nc_drilllegend; FORM nc_drilllegend filename \"%s\"; FORM nc_drilllegend output_unit %s; FORM nc_drilllegend drill_title \"DRILL CHART: $lay_nams$\"; FORM nc_drilllegend backdrill_title \"BACKDRILL: $lay_nams$\"; FORM nc_drilllegend counter_title \"COUNTERBORE/COUNTERSINK: $lay_nams$\"; FORM nc_drilllegend ascending YES; FORM nc_drilllegend platedf YES; FORM nc_drilllegend layer_pair_legends YES; FORM nc_drilllegend backdrill_legends YES; FORM nc_drilllegend counter_legends YES;%s FORM nc_drilllegend tolerance_drill YES; FORM nc_drilllegend tolerance_travel YES; FORM nc_drilllegend tool_size NO; FORM nc_drilllegend rotation YES; FORM nc_drilllegend non_standard YES; FORM nc_drilllegend total_drill NO; FORM nc_drilllegend separate_slot YES; FORM nc_drilllegend suppress_tolerance YES; FORM nc_drilllegend suppress_toolsize YES; FORM nc_drilllegend suppress_rotation YES; FORM nc_drilllegend done; setwindow pcb%s"
      safeTpl formUnitLabel cavityClause pickClause
    )
  )
)

;-----------------------------------------------------------------------------
; Public Programmatic API
;-----------------------------------------------------------------------------

procedure( abcNcLegendRun(@key (templateFile nil) (position nil) (interactive nil))
  let( (design errMsg brdDir unitPair unitStr uInfo formUnitLabel normUnit
        tplRes tplPath savedVis savedEnabled savedOnButtons savedCwd
        holeScan hasDrillHoles hasSlotHoles hasHoles hasExisting allExpectedExist
        placementMode pickPos interactivePostCmd
        cmd shellOk afterSubs afterGrps sub slotCreated drillCount fullSub
        hasSlots details resultOk)
    _abcResetLastResult("nc_legend")
    resultOk = nil
    interactivePostCmd = nil
    design = axlDBGetDesign()

    cond(
      (!design
        errMsg = "AB-Consult Drill / Route Legend Error: no active design open."
        axlMsgPut("%s" errMsg)
        _abcRecordLastResult("nc_legend" nil ?errors list(errMsg))
      )
      (position && !_abcNcLegValidatePosition(position)
        errMsg = sprintf(nil "AB-Consult Drill / Route Legend Error: invalid ?position %L (expected '(x y) numbers)." position)
        axlMsgPut("%s" errMsg)
        _abcRecordLastResult("nc_legend" nil ?errors list(errMsg))
      )
      (t
        axlDBRefreshId(nil)
        design = axlDBGetDesign()
        brdDir = _abcGetBrdDir()
        unitPair = axlDBGetDesignUnits()
        unitStr = if( unitPair && stringp(car(unitPair)) then car(unitPair) else "millimeters" )
        uInfo = _abcNcLegUnitInfo(unitStr)
        formUnitLabel = car(uInfo)
        normUnit = caddr(uInfo)

        tplRes = _abcNcLegResolveTemplate(templateFile brdDir normUnit)
        tplPath = car(tplRes)
        errMsg = cadr(tplRes)

        if( !tplPath then
          axlMsgPut("%s" errMsg)
          _abcRecordLastResult("nc_legend" nil ?errors list(errMsg))
        else
          savedVis = axlVisibleGet()
          savedEnabled = axlGetFindFilter(nil)
          savedOnButtons = axlGetFindFilter(t)
          savedCwd = getWorkingDir()
          hasHoles = nil
          hasExisting = nil
          placementMode = nil
          pickPos = nil
          afterSubs = nil

          unwindProtect(
            progn(
              holeScan = _abcNcLegScanBoardHoles(design)
              hasDrillHoles = car(holeScan)
              hasSlotHoles = cadr(holeScan)
              hasHoles = (hasDrillHoles || hasSlotHoles)
              if( !hasHoles then
                placementMode = "skipped"
                axlMsgPut("AB-Consult Drill / Route Legend Info: no drill holes, vias, or slots found; no legend placed.")
                details = list(nil
                  'subclasses nil
                  'drillLegendCount 0
                  'slotLegendCreated nil
                  'hasHoles nil
                  'hasSlots nil
                  'units normUnit
                  'templatePath tplPath
                  'placementMode placementMode
                  'position nil
                  'updatedExisting nil
                )
                resultOk = _abcRecordLastResult("nc_legend" t ?details details)
              else
                hasExisting = _abcNcLegHasExistingLegend(design)
                allExpectedExist = hasExisting && _abcNcLegAllExpectedExist(design hasDrillHoles hasSlotHoles)
                cond(
                  (allExpectedExist
                    placementMode = "existing"
                    pickPos = list(0.0 0.0)
                  )
                  (position
                    placementMode = "explicit"
                    pickPos = list(float(car(position)) float(cadr(position)))
                  )
                  (interactive
                    ; Hand off directly to Allegro's native ncdrill legend cursor (with live box preview)
                    placementMode = "interactive"
                    interactivePostCmd = _abcNcLegBuildShellCmd(tplPath formUnitLabel nil)
                    axlMsgPut("AB-Consult Drill / Route Legend: pick origin on canvas to place legend(s) using template '%s'." tplPath)
                    details = list(nil
                      'subclasses nil
                      'drillLegendCount 0
                      'slotLegendCreated nil
                      'hasHoles t
                      'hasSlots (if hasSlotHoles then t else nil)
                      'units normUnit
                      'templatePath tplPath
                      'placementMode placementMode
                      'position nil
                      'updatedExisting hasExisting
                    )
                    resultOk = _abcRecordLastResult("nc_legend" t ?details details)
                  )
                  (t
                    placementMode = "auto"
                    pickPos = _abcNcLegComputeAutoPosition()
                  )
                )

                unless( interactivePostCmd
                  cmd = _abcNcLegBuildShellCmd(tplPath formUnitLabel pickPos)
                  shellOk = errset(axlShell(cmd) t)
                  axlDBRefreshId(nil)
                  design = axlDBGetDesign()
                  afterSubs = _abcNcLegGetPopulatedSubclasses()
                  afterGrps = _abcNcLegGetLegendGroups(design)

                  if( !(shellOk && car(shellOk)) || (null(afterSubs) && null(afterGrps)) then
                    errMsg = "AB-Consult Drill / Route Legend Error: native ncdrill legend failed to generate legend graphics."
                    axlMsgPut("%s" errMsg)
                    details = list(nil
                      'subclasses afterSubs
                      'drillLegendCount 0
                      'slotLegendCreated nil
                      'hasHoles t
                      'hasSlots nil
                      'units normUnit
                      'templatePath tplPath
                      'placementMode placementMode
                      'position (if hasExisting then nil else pickPos)
                      'updatedExisting hasExisting
                    )
                    resultOk = _abcRecordLastResult("nc_legend" nil ?errors list(errMsg) ?details details)
                  else
                    slotCreated = nil
                    drillCount = 0
                    foreach( sub afterSubs
                      if( _abcNcLegIsSlotSubclass(sub) then
                        slotCreated = t
                      else
                        drillCount++
                      )
                    )
                    hasSlots = slotCreated
                    unless( hasSlots
                      axlMsgPut("AB-Consult Drill / Route Legend Info: no slotted holes found; separate slot legend not created.")
                    )
                    axlMsgPut("AB-Consult Drill / Route Legend: %s %d drill legend(s)%s using template '%s'."
                      (if hasExisting then "updated" else "generated")
                      drillCount
                      (if slotCreated then " and 1 slot legend" else "")
                      tplPath)
                    details = list(nil
                      'subclasses afterSubs
                      'drillLegendCount drillCount
                      'slotLegendCreated slotCreated
                      'hasHoles t
                      'hasSlots hasSlots
                      'units normUnit
                      'templatePath tplPath
                      'placementMode placementMode
                      'position (if hasExisting then nil else pickPos)
                      'updatedExisting hasExisting
                    )
                    resultOk = _abcRecordLastResult("nc_legend" t ?details details)
                  )
                )
              )
            )
            progn(
              axlClearSelSet()
              axlSetFindFilter(
                ?enabled (if savedEnabled then cons("NOALL" savedEnabled) else '("NOALL"))
                ?onButtons (if savedOnButtons then cons("NOALL" savedOnButtons) else '("NOALL"))
              )
              when( stringp(savedCwd) && savedCwd != "" && isDir(savedCwd)
                changeWorkingDir(savedCwd)
              )
              when( savedVis
                axlVisibleSet(_abcSanitizeVisList(savedVis))
              )
              when( resultOk && afterSubs
                foreach( sub afterSubs
                  fullSub = strcat("MANUFACTURING/" sub)
                  when( axlIsLayer(fullSub)
                    axlVisibleLayer(fullSub t)
                  )
                )
              )
              axlVisibleUpdate(t)
            )
          )
          ; Post interactive native ncdrill legend command AFTER restoring board state
          when( interactivePostCmd
            axlShellPost(interactivePostCmd)
          )
        )
      )
    )
    resultOk
  )
)

;-----------------------------------------------------------------------------
; Interactive & CLI Command Entry Point
;-----------------------------------------------------------------------------

procedure( abcNcLegendCmd(@rest args)
  let( (modeArg rest tplArg errMsg)
    cond(
      (null(args)
        abcNcLegendRun(?interactive t)
      )
      (t
        modeArg = car(args)
        if( !_abcIsBatchModeArg(modeArg) then
          errMsg = sprintf(nil "AB-Consult Drill / Route Legend Error: unknown argument %L (use no args for interactive mode, or 'batch [<templateFile>]')." modeArg)
          axlMsgPut("%s" errMsg)
          _abcRecordLastResult("nc_legend" nil ?errors list(errMsg))
        else
          rest = cdr(args)
          if( length(rest) > 1 then
            errMsg = sprintf(nil "AB-Consult Drill / Route Legend Error: too many arguments (%d given; expected 'batch [<templateFile>]')." length(rest))
            axlMsgPut("%s" errMsg)
            _abcRecordLastResult("nc_legend" nil ?errors list(errMsg))
          else
            tplArg = nil
            when( rest && car(rest) != nil
              tplArg = _abcTrim(car(rest))
              when( tplArg == "" || tplArg == "-"
                tplArg = nil
              )
            )
            abcNcLegendRun(?templateFile tplArg ?interactive nil)
          )
        )
      )
    )
  )
)

axlCmdRegister("abc_nc_legend" 'abcNcLegendCmd ?cmdType "general")
