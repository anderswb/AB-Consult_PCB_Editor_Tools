;=============================================================================
; AB-Consult - Pick n Place Export Tool for Cadence PCB Editor 23.1
; Exports Pick and Place files split by mount technology (SMD / THR)
; and board side (Top / Bottom).
;=============================================================================

;-----------------------------------------------------------------------------
; Inline Form Definitions
; Rules (Cadence SPB 23.1 finline.il):
;   - Every non-blank line must contain a tab character
;   - Escape double quotes with \"
;   - Escape or avoid parentheses ()
;-----------------------------------------------------------------------------

_abcPnpMainFormDefn = '("
	FILE_TYPE=FORM_DEFN VERSION=2
	FORM
	FIXED
	PORT 62 21
	HEADER \"AB-Consult - Pick n Place Export\"

	TILE

	TEXT \"Prefix:\"
	FLOC 2 2
	ENDTEXT

	FIELD design_name
	FLOC 18 2
	STRFILLIN 40 128
	ENDFIELD

	GROUP \"Coordinate Origin\"
	FLOC 2 5
	FSIZE 58 5
	ENDGROUP

	FIELD origin_symbol
	FLOC 4 7
	CHECKLIST \"Symbol Origin\" \"origin_grp\"
	ENDFIELD

	FIELD origin_body
	FLOC 30 7
	CHECKLIST \"Body Center\" \"origin_grp\"
	ENDFIELD

	TEXT \"Output Directory:\"
	FLOC 2 12
	ENDTEXT

	FIELD output_dir
	FLOC 18 12
	STRFILLIN 29 512
	ENDFIELD

	FIELD browse_btn
	FLOC 50 12
	MENUBUTTON \"Browse...\" 10 3
	ENDFIELD

	FIELD cancel_btn
	FLOC 10 17
	MENUBUTTON \"Cancel\" 12 3
	ENDFIELD

	FIELD save_btn
	FLOC 25 17
	MENUBUTTON \"Save\" 12 3
	ENDFIELD

	FIELD save_run_btn
	FLOC 40 17
	MENUBUTTON \"Save && Run\" 14 3
	ENDFIELD

	ENDTILE
	ENDFORM
")

_abcPnpAmbigFormDefn = '("
	FILE_TYPE=FORM_DEFN VERSION=2
	FORM
	FIXED
	PORT 60 21
	HEADER \"Classify Ambiguous Footprint\"

	TILE

	TEXT
	FLOC 2 1
	INFO progress_info 56
	ENDTEXT

	TEXT \"Footprint:\"
	FLOC 2 3
	ENDTEXT

	TEXT
	FLOC 17 3
	INFO fp_info 41
	ENDTEXT

	TEXT \"Reason:\"
	FLOC 2 5
	ENDTEXT

	TEXT
	FLOC 17 5
	INFO reason_info 41
	ENDTEXT

	TEXT \"Components:\"
	FLOC 2 7
	ENDTEXT

	TEXT
	FLOC 17 7
	INFO count_info 41
	ENDTEXT

	TEXT \"Affected REFDES:\"
	FLOC 2 9
	ENDTEXT

	FIELD refdes_list
	FLOC 2 11
	LIST \"\" 56 5
	ENDFIELD

	FIELD sm_btn
	FLOC 2 17
	MENUBUTTON \"SM\" 12 3
	ENDFIELD

	FIELD th_btn
	FLOC 16 17
	MENUBUTTON \"TH\" 12 3
	ENDFIELD

	FIELD none_btn
	FLOC 30 17
	MENUBUTTON \"Exclude\" 12 3
	ENDFIELD

	FIELD cancel_btn
	FLOC 45 17
	MENUBUTTON \"Cancel\" 12 3
	ENDFIELD

	ENDTILE
	ENDFORM
")

;-----------------------------------------------------------------------------
; Formatting Helpers
;-----------------------------------------------------------------------------

procedure( _abcPnpPadRight(text width)
  let( (out)
    out = if( stringp(text) then text else "" )
    while( strlen(out) < width
      out = strcat(out " ")
    )
    out
  )
)

procedure( _abcPnpFormatColStr(text width maxLen)
  let( (s)
    s = if( stringp(text) then text else "" )
    when( maxLen && strlen(s) > maxLen
      s = substring(s 1 maxLen)
    )
    if( strlen(s) < width then
      _abcPnpPadRight(s width)
    else
      strcat(s " ")
    )
  )
)

procedure( _abcPnpFormatColFloat(num width)
  let( (v s)
    v = float(num)
    when( abs(v) < 0.0005
      v = 0.0
    )
    s = sprintf(nil "%.3f" v)
    if( strlen(s) < width then
      _abcPnpPadRight(s width)
    else
      strcat(s " ")
    )
  )
)

procedure( _abcPnpFormatDate()
  let( (parts mon day yr)
    parts = parseString(getCurrentTime() " ")
    if( length(parts) >= 4 then
      mon = nth(0 parts)
      day = atoi(nth(1 parts))
      yr  = nth(3 parts)
      sprintf(nil "%02d %s %s" day mon yr)
    else
      getCurrentTime()
    )
  )
)

;-----------------------------------------------------------------------------
; Property Dictionary & Classification Helpers
;-----------------------------------------------------------------------------

procedure( _abcPnpNormalizeType(rawVal)
  let( (s)
    s = upperCase(_abcTrim(rawVal))
    cond(
      (s == "" nil)
      (member(s '("SM" "TH" "NONE")) s)
      (t list('invalid s))
    )
  )
)

procedure( _abcPnpEnsurePropDict()
  let( (entry validObjs targetObjs)
    entry = axlDBGetPropDictEntry("PNP_TYPE")
    unless( entry
      validObjs = axlDBGetPropDictEntry(nil)
      targetObjs = setof(o validObjs (stringp(o) && pcreMatchp("^(COMPONENT|SYMBOL)" upperCase(o))))
      when( targetObjs
        entry = axlDBCreatePropDictEntry("PNP_TYPE" "STRING" targetObjs)
      )
      unless( entry
        entry = axlDBCreatePropDictEntry("PNP_TYPE" "STRING" t)
      )
    )
    entry
  )
)

procedure( _abcPnpResolvePropType(comp sym)
  let( (raw res refName)
    refName = if( comp && comp->name then comp->name else sym->refdes )
    res = nil
    raw = comp && comp->prop && comp->prop->PNP_TYPE
    when( raw
      res = _abcPnpNormalizeType(raw)
      when( listp(res) && car(res) == 'invalid
        axlMsgPut("AB-Consult PnP Warning: %s has invalid component PNP_TYPE %L; ignoring." refName cadr(res))
        res = nil
      )
    )
    unless( res
      raw = sym && sym->prop && sym->prop->PNP_TYPE
      when( raw
        res = _abcPnpNormalizeType(raw)
        when( listp(res) && car(res) == 'invalid
          axlMsgPut("AB-Consult PnP Warning: %s has invalid symbol PNP_TYPE %L; ignoring." refName cadr(res))
          res = nil
        )
      )
    )
    unless( res
      raw = sym && sym->definition && sym->definition->prop && sym->definition->prop->PNP_TYPE
      when( raw
        res = _abcPnpNormalizeType(raw)
        when( listp(res) && car(res) == 'invalid
          axlMsgPut("AB-Consult PnP Warning: %s has invalid symdef PNP_TYPE %L; ignoring." refName cadr(res))
          res = nil
        )
      )
    )
    res
  )
)

procedure( _abcPnpGetPinPlating(pin)
  let( (plating)
    plating = nil
    when( pin->definition && pin->definition->plating
      plating = pin->definition->plating
    )
    when( !plating && pin->definition && pin->definition->definition && pin->definition->definition->plating
      plating = pin->definition->definition->plating
    )
    when( !plating && pin->name
      plating = axlDBGetDrillPlating(pin->name)
    )
    plating
  )
)

procedure( _abcPnpClassifyByPins(sym)
  let( (hasSmd hasPth hasNpth plating)
    hasSmd = nil
    hasPth = nil
    hasNpth = nil
    foreach( pin sym->pins
      if( pin->isThrough then
        plating = _abcPnpGetPinPlating(pin)
        if( stringp(plating) && rexMatchp("NON" upperCase(plating)) then
          hasNpth = t
        else
          hasPth = t
        )
      else
        hasSmd = t
      )
    )
    cond(
      (!hasSmd && !hasPth && !hasNpth list("SM" nil))
      (hasSmd && !hasPth list("SM" nil))
      (!hasSmd && hasPth list("TH" nil))
      (hasSmd && hasPth list('ambiguous "SMD + PTH"))
      (t list('ambiguous "NPTH only"))
    )
  )
)

procedure( _abcPnpGetValue(comp)
  let( (raw)
    raw = comp && comp->prop && comp->prop->VALUE
    when( null(raw) || (stringp(raw) && _abcTrim(raw) == "")
      raw = comp && comp->compdef && comp->compdef->prop && comp->compdef->prop->VALUE
    )
    _abcTrim(raw)
  )
)

procedure( _abcPnpGetOriginXY(sym originMode)
  let( (xy)
    if( originMode == 'bodyCenter then
      xy = axlDBAltOrigin('center sym)
      if( xy then xy else sym->xy )
    else
      sym->xy
    )
  )
)

;-----------------------------------------------------------------------------
; Batch-Test / Programmatic Property Helpers
;-----------------------------------------------------------------------------

procedure( abcPnpSetPnpTypeByFootprint(fpName pnpType)
  let( (cleanFp normType design cnt sym res)
    cleanFp = _abcTrim(fpName)
    normType = _abcPnpNormalizeType(pnpType)
    cond(
      (cleanFp == ""
        axlMsgPut("AB-Consult PnP Error: footprint name cannot be empty.")
        nil
      )
      (!stringp(normType)
        axlMsgPut("AB-Consult PnP Error: invalid PNP_TYPE %L (expected SM, TH, or NONE)." pnpType)
        nil
      )
      (!_abcPnpEnsurePropDict()
        axlMsgPut("AB-Consult PnP Error: failed to create PNP_TYPE property dictionary entry.")
        nil
      )
      (t
        design = axlDBGetDesign()
        if( !design then
          axlMsgPut("AB-Consult PnP Error: no active design open.")
          nil
        else
          cnt = 0
          foreach( comp design->components
            sym = comp->symbol
            when( sym && sym->name == cleanFp
              res = axlDBAddProp(comp list("PNP_TYPE" normType))
              when( res && car(res)
                axlDBRefreshId(comp)
                cnt++
              )
            )
          )
          when( cnt == 0
            axlMsgPut("AB-Consult PnP Warning: no placed components matched footprint %L." cleanFp)
          )
          cnt
        )
      )
    )
  )
)

procedure( abcPnpSetPnpTypeByRefdes(refdes pnpType)
  let( (cleanRef normType design cnt res)
    cleanRef = _abcTrim(refdes)
    normType = _abcPnpNormalizeType(pnpType)
    cond(
      (cleanRef == ""
        axlMsgPut("AB-Consult PnP Error: REFDES cannot be empty.")
        nil
      )
      (!stringp(normType)
        axlMsgPut("AB-Consult PnP Error: invalid PNP_TYPE %L (expected SM, TH, or NONE)." pnpType)
        nil
      )
      (!_abcPnpEnsurePropDict()
        axlMsgPut("AB-Consult PnP Error: failed to create PNP_TYPE property dictionary entry.")
        nil
      )
      (t
        design = axlDBGetDesign()
        if( !design then
          axlMsgPut("AB-Consult PnP Error: no active design open.")
          nil
        else
          cnt = 0
          foreach( comp design->components
            when( comp->symbol && comp->name == cleanRef
              res = axlDBAddProp(comp list("PNP_TYPE" normType))
              when( res && car(res)
                axlDBRefreshId(comp)
                cnt++
              )
            )
          )
          when( cnt == 0
            axlMsgPut("AB-Consult PnP Warning: no placed components matched REFDES %L." cleanRef)
          )
          cnt
        )
      )
    )
  )
)

;-----------------------------------------------------------------------------
; Modal Forms (Main Export Dialog & Ambiguous Footprint Prompt)
;-----------------------------------------------------------------------------

procedure( _abcPnpMainFormCB(fw)
  let( (dName normStem stemCheck oDir dirCheck startDir picked)
    cond(
      (fw->curField == "browse_btn"
        oDir = _abcTrim(axlFormGetField(fw "output_dir"))
        startDir = _abcResolveOutputDir(oDir)
        unless( isDir(startDir)
          startDir = _abcGetBrdDir()
        )
        picked = axlDMDirectoryBrowse(startDir t ?title "Select Output Directory")
        when( stringp(picked) && picked != ""
          axlFormSetField(fw "output_dir" axlOSSlash(picked))
        )
      )
      (fw->curField == "save_btn" || fw->curField == "save_run_btn"
        dName = _abcTrim(axlFormGetField(fw "design_name"))
        oDir  = _abcTrim(axlFormGetField(fw "output_dir"))
        stemCheck = if( dName == "" then
          list(t nil)
        else
          normStem = _abcNormalizeBaseStem(dName)
          _abcValidateStem(normStem ?allowDot t ?allowPercent t)
        )
        dirCheck = _abcValidateOutputDir(oDir)
        cond(
          (!car(stemCheck)
            axlUIConfirm(cadr(stemCheck) 'error)
          )
          (!car(dirCheck)
            axlUIConfirm(cadr(dirCheck) 'error)
          )
          (t
            fw->abcDesignName = dName
            fw->abcOutputDir  = oDir
            fw->abcOriginMode = if( axlFormGetField(fw "origin_body") then 'bodyCenter else 'symbol )
            fw->abcAction     = if( fw->curField == "save_btn" then 'save else 'save_run )
            axlFormClose(fw)
          )
        )
      )
      (fw->curField == "cancel_btn" || fw->doneState != 0
        fw->abcAction = 'cancel
        axlFormClose(fw)
      )
    )
  )
)

procedure( _abcPnpShowMainForm()
  let( (design brdDir defaultStem defaultOutDir savedOrig formSym fw action dName oDir relOut oMode runOk)
    design = axlDBGetDesign()
    if( !design then
      axlMsgPut("AB-Consult PnP Error: no active design open.")
      axlUIConfirm("No active design open." 'error)
      _abcResetLastResult("pnp")
      _abcRecordLastResult("pnp" nil ?errors list("No active design open."))
      nil
    else
      brdDir = _abcGetBrdDir()
      defaultStem = _abcGetUiInitialPrefix("pnp" t design)
      defaultOutDir = _abcResolveToolOutputDir(nil "pnp" brdDir)
      savedOrig = lowerCase(_abcTrim(_abcGetSetting("pnp" "origin_mode" "symbol")))
      formSym = gensym('_abcPnpMainForm)
      set(formSym nil)
      fw = axlFormCreate(
        formSym
        list("abc_pnp_main" _abcPnpMainFormDefn)
        '("center" "block" "msglines" 0)
        '_abcPnpMainFormCB
        t
        nil
      )
      if( !fw then
        nil
      else
        fw->abcAction = nil
        axlFormSetField(fw "design_name" defaultStem)
        axlFormSetField(fw "origin_symbol" (savedOrig != "bodycenter"))
        axlFormSetField(fw "origin_body" (savedOrig == "bodycenter"))
        axlFormSetField(fw "output_dir" defaultOutDir)
        axlFormDisplay(fw)
        axlUIWBlock(fw)

        action = fw->abcAction
        dName  = fw->abcDesignName
        oDir   = fw->abcOutputDir
        oMode  = fw->abcOriginMode
        set(formSym nil)

        cond(
          (action == 'save || action == 'save_run
            relOut = _abcToRelativeOutputDir(oDir brdDir)
            _abcSetSectionSettings("pnp" list(
              list("prefix" dName)
              list("output_dir" relOut)
              list("origin_mode" (if oMode == 'bodyCenter then "bodyCenter" else "symbol"))
            ))
            if( action == 'save then
              axlMsgPut("AB-Consult PnP Export: settings saved to ABC_SETTINGS (remember to save .brd).")
              t
            else
              runOk = abcPnpRun(
                ?outputDir oDir
                ?prefix dName
                ?originMode oMode
                ?interactive t
              )
              runOk
            )
          )
          (t nil)
        )
      )
    )
  )
)

procedure( _abcPnpAmbigFormCB(fw)
  case( fw->curField
    ("sm_btn"
      fw->abcChoice = "SM"
      axlFormClose(fw)
    )
    ("th_btn"
      fw->abcChoice = "TH"
      axlFormClose(fw)
    )
    ("none_btn"
      fw->abcChoice = "NONE"
      axlFormClose(fw)
    )
    ("cancel_btn"
      fw->abcChoice = nil
      axlFormClose(fw)
    )
    (t
      when( fw->doneState != 0
        fw->abcChoice = nil
        axlFormClose(fw)
      )
    )
  )
)

procedure( _abcPnpPromptAmbiguous(fpName reason refdesList idx total)
  let( (formSym fw choice)
    formSym = gensym('_abcPnpAmbigForm)
    set(formSym nil)
    fw = axlFormCreate(
      formSym
      list("abc_pnp_ambig" _abcPnpAmbigFormDefn)
      '("center" "block" "msglines" 0)
      '_abcPnpAmbigFormCB
      t
      nil
    )
    if( !fw then
      nil
    else
      fw->abcChoice = nil
      axlFormSetField(fw "progress_info" sprintf(nil "Ambiguous footprint %d of %d" idx total))
      axlFormSetField(fw "fp_info" fpName)
      axlFormSetField(fw "reason_info" reason)
      axlFormSetField(fw "count_info" sprintf(nil "%d" length(refdesList)))
      axlFormSetField(fw "refdes_list" refdesList)
      axlFormDisplay(fw)
      axlUIWBlock(fw)

      choice = fw->abcChoice
      set(formSym nil)
      choice
    )
  )
)

;-----------------------------------------------------------------------------
; File Writer
;-----------------------------------------------------------------------------

procedure( _abcPnpWriteCategoryFile(filePath techLabel layerLabel headerDesign dateStr boardUnits originLabel rowTable refList)
  let( (port sortedRefs stars dashes entry x y rot fp val line writeRes)
    sortedRefs = _abcSortNat(refList)
    port = outfile(filePath "w")
    if( !port then
      axlMsgPut("AB-Consult PnP Error: could not open %s for writing." filePath)
      nil
    else
      writeRes = unwindProtect(
        progn(
          stars  = "***************************************************************************"
          dashes = "---------------------------------------------------------------------------"
          fprintf(port "%s\n" stars)
          fprintf(port "*\n")
          fprintf(port "* Pick and place data for %s on %s Layer\n" techLabel layerLabel)
          fprintf(port "*\n")
          fprintf(port "* Design name is: \"%s\"\n" headerDesign)
          fprintf(port "*\n")
          fprintf(port "* Date: %s\n" dateStr)
          fprintf(port "*\n")
          fprintf(port "* Data units = %s and Data are space separated\n" boardUnits)
          fprintf(port "* Coordinate origin = %s\n" originLabel)
          fprintf(port "*\n")
          fprintf(port "%s\n" stars)
          fprintf(port "REFDES  X        Y        ROT      FOOTPRINT                        VALUE\n")
          fprintf(port "%s\n" dashes)

          foreach( ref sortedRefs
            entry = rowTable[ref]
            x   = nth(0 entry)
            y   = nth(1 entry)
            rot = nth(2 entry)
            fp  = nth(3 entry)
            val = nth(4 entry)
            line = strcat(
              _abcPnpFormatColStr(ref 8 7)
              _abcPnpFormatColFloat(x 9)
              _abcPnpFormatColFloat(y 9)
              _abcPnpFormatColFloat(rot 9)
              _abcPnpFormatColStr(fp 33 32)
              val
            )
            fprintf(port "%s\n" line)
          )
          length(sortedRefs)
        )
        when( port
          close(port)
          port = nil
        )
      )
      writeRes
    )
  )
)

;-----------------------------------------------------------------------------
; Core Export Runner (Decoupled Headless + Interactive API)
;-----------------------------------------------------------------------------

procedure( abcPnpRun(@key (outputDir nil) (designName nil) (prefix nil) (originMode 'symbol) (interactive nil))
  let( (design dirCheck explicitStem stem stemCheck resolvedDir headerDesign originLabel
        unitsInfo boardUnits dateStr warnings errors
        smTopTbl smBotTbl thTopTbl thBotTbl
        smTopRefs smBotRefs thTopRefs thBotRefs
        seenRefs ambigGroups ambigKeys excludedCount attachedCount
        comp sym ref fpName side xy rot val propType pinRes cls reason
        existing groupList idx totalFp chosen choiceMap entry
        aborted writeOk writtenSummary skippedSummary generatedFiles rowCounts
        catDefs techLabel layerLabel suffix tbl refs outFile cnt msg warnMsg errMsg addRes)

    _abcResetLastResult("pnp")
    warnings = nil
    errors = nil
    design = axlDBGetDesign()
    dirCheck = _abcValidateOutputDir(outputDir)

    cond(
      (!design
        errMsg = "AB-Consult PnP Error: no active design open."
        axlMsgPut("%s" errMsg)
        when( interactive
          axlUIConfirm("No active design open." 'error)
        )
        _abcRecordLastResult("pnp" nil ?errors list(errMsg))
      )
      (!member(originMode '(symbol bodyCenter))
        errMsg = sprintf(nil "AB-Consult PnP Error: unsupported originMode %L (expected 'symbol or 'bodyCenter)." originMode)
        axlMsgPut("%s" errMsg)
        when( interactive
          axlUIConfirm(errMsg 'error)
        )
        _abcRecordLastResult("pnp" nil ?errors list(errMsg))
      )
      (!car(dirCheck)
        errMsg = sprintf(nil "AB-Consult PnP Error: %s" cadr(dirCheck))
        axlMsgPut("%s" errMsg)
        when( interactive
          axlUIConfirm(cadr(dirCheck) 'error)
        )
        _abcRecordLastResult("pnp" nil ?errors list(errMsg))
      )
      (t
        axlDBRefreshId(nil)
        design = axlDBGetDesign()

        explicitStem = cond(
          (stringp(prefix) prefix)
          (stringp(designName) designName)
          (t nil)
        )
        stem = _abcResolveToolPrefix(explicitStem "pnp" t design ?emptyFallback nil)
        stemCheck = if( null(stem) then
          list(t nil)
        else
          _abcValidateStem(stem ?allowDot t ?allowPercent t)
        )

        if( !car(stemCheck) then
          errMsg = sprintf(nil "AB-Consult PnP Error: %s" cadr(stemCheck))
          axlMsgPut("%s" errMsg)
          when( interactive
            axlUIConfirm(cadr(stemCheck) 'error)
          )
          _abcRecordLastResult("pnp" nil ?errors list(errMsg))
        else
          headerDesign = _abcGetDesignName()
          resolvedDir = _abcResolveToolOutputDir(outputDir "pnp")
          originLabel = if( originMode == 'bodyCenter then "Body Center" else "Symbol Origin" )

          unitsInfo = axlDBGetDesignUnits()
          boardUnits = if( unitsInfo && stringp(car(unitsInfo)) then car(unitsInfo) else "millimeters" )
          dateStr = _abcPnpFormatDate()

          smTopTbl = makeTable("smTop" nil)
          smBotTbl = makeTable("smBot" nil)
          thTopTbl = makeTable("thTop" nil)
          thBotTbl = makeTable("thBot" nil)
          smTopRefs = nil
          smBotRefs = nil
          thTopRefs = nil
          thBotRefs = nil
          seenRefs = makeTable("seenRefs" nil)
          ambigGroups = makeTable("ambigGroups" nil)
          excludedCount = 0
          attachedCount = 0

          foreach( comp design->components
            sym = comp->symbol
            ref = _abcTrim(if( comp->name then comp->name else (sym && sym->refdes) ))
            when( sym && ref != ""
              fpName = _abcTrim(sym->name)
              side   = if( sym->isMirrored then 'bot else 'top )
              xy     = _abcPnpGetOriginXY(sym originMode)
              rot    = if( sym->rotation then sym->rotation else 0.0 )
              val    = _abcPnpGetValue(comp)

              propType = _abcPnpResolvePropType(comp sym)
              if( propType then
                cls = propType
                reason = nil
              else
                pinRes = _abcPnpClassifyByPins(sym)
                cls    = car(pinRes)
                reason = cadr(pinRes)
              )

              cond(
                (cls == "NONE"
                  excludedCount++
                )
                (cls == 'ambiguous
                  existing = ambigGroups[fpName]
                  entry = list(comp ref side xy rot fpName val reason)
                  if( existing then
                    ambigGroups[fpName] = cons(entry existing)
                  else
                    ambigGroups[fpName] = list(entry)
                  )
                )
                (null(xy) || null(car(xy)) || null(cadr(xy))
                  warnMsg = sprintf(nil "Skipped component %s (%s): missing origin coordinates." ref fpName)
                  axlMsgPut("AB-Consult PnP Warning: %s" warnMsg)
                  warnings = cons(warnMsg warnings)
                )
                (seenRefs[ref]
                  warnMsg = sprintf(nil "Duplicate REFDES '%s' encountered (footprint %s); keeping first entry and skipping duplicate." ref fpName)
                  axlMsgPut("AB-Consult PnP Warning: %s" warnMsg)
                  warnings = cons(warnMsg warnings)
                )
                (cls == "SM"
                  seenRefs[ref] = t
                  if( side == 'top then
                    smTopTbl[ref] = list(car(xy) cadr(xy) rot fpName val)
                    smTopRefs = cons(ref smTopRefs)
                  else
                    smBotTbl[ref] = list(car(xy) cadr(xy) rot fpName val)
                    smBotRefs = cons(ref smBotRefs)
                  )
                )
                (cls == "TH"
                  seenRefs[ref] = t
                  if( side == 'top then
                    thTopTbl[ref] = list(car(xy) cadr(xy) rot fpName val)
                    thTopRefs = cons(ref thTopRefs)
                  else
                    thBotTbl[ref] = list(car(xy) cadr(xy) rot fpName val)
                    thBotRefs = cons(ref thBotRefs)
                  )
                )
              )
            )
          )

          ambigKeys = nil
          foreach( k ambigGroups
            ambigKeys = cons(k ambigKeys)
          )
          ambigKeys = _abcSortNat(ambigKeys)
          totalFp = length(ambigKeys)
          aborted = nil

          when( totalFp > 0
            if( !interactive then
              errMsg = sprintf(nil "AB-Consult PnP Error: %d unresolved ambiguous footprint(s) in headless mode." totalFp)
              axlMsgPut("%s" errMsg)
              errors = cons(errMsg errors)
              foreach( fpKey ambigKeys
                groupList = ambigGroups[fpKey]
                reason = nth(7 car(groupList))
                let( (refsForFp)
                  refsForFp = _abcSortNat(mapcar(lambda((e) nth(1 e)) groupList))
                  axlMsgPut("  - %s (%s, %d): %s" fpKey reason length(refsForFp) buildString(refsForFp ", "))
                )
              )
              aborted = t
            else
              choiceMap = makeTable("choiceMap" nil)
              idx = 0
              foreach( fpKey ambigKeys
                unless( aborted
                  idx++
                  groupList = ambigGroups[fpKey]
                  reason = nth(7 car(groupList))
                  let( (refsForFp)
                    refsForFp = _abcSortNat(mapcar(lambda((e) nth(1 e)) groupList))
                    chosen = _abcPnpPromptAmbiguous(fpKey reason refsForFp idx totalFp)
                    if( chosen then
                      choiceMap[fpKey] = chosen
                    else
                      aborted = t
                    )
                  )
                )
              )

              if( aborted then
                errMsg = "AB-Consult PnP: export cancelled by user. No properties modified and no files written."
                axlMsgPut("%s" errMsg)
                errors = cons(errMsg errors)
              else
                unless( _abcPnpEnsurePropDict()
                  errMsg = "AB-Consult PnP Error: failed to ensure PNP_TYPE property dictionary entry."
                  axlMsgPut("%s" errMsg)
                  errors = cons(errMsg errors)
                  aborted = t
                )
                unless( aborted
                  foreach( fpKey ambigKeys
                    chosen = choiceMap[fpKey]
                    groupList = ambigGroups[fpKey]
                    foreach( item groupList
                      comp   = nth(0 item)
                      ref    = nth(1 item)
                      side   = nth(2 item)
                      xy     = nth(3 item)
                      rot    = nth(4 item)
                      fpName = nth(5 item)
                      val    = nth(6 item)
                      addRes = axlDBAddProp(comp list("PNP_TYPE" chosen))
                      when( addRes && car(addRes)
                        axlDBRefreshId(comp)
                        attachedCount++
                      )
                      cond(
                        (chosen == "NONE"
                          excludedCount++
                        )
                        (null(xy) || null(car(xy)) || null(cadr(xy))
                          warnMsg = sprintf(nil "Skipped component %s (%s): missing origin coordinates." ref fpName)
                          axlMsgPut("AB-Consult PnP Warning: %s" warnMsg)
                          warnings = cons(warnMsg warnings)
                        )
                        (seenRefs[ref]
                          warnMsg = sprintf(nil "Duplicate REFDES '%s' encountered (footprint %s); keeping first entry and skipping duplicate." ref fpName)
                          axlMsgPut("AB-Consult PnP Warning: %s" warnMsg)
                          warnings = cons(warnMsg warnings)
                        )
                        (chosen == "SM"
                          seenRefs[ref] = t
                          if( side == 'top then
                            smTopTbl[ref] = list(car(xy) cadr(xy) rot fpName val)
                            smTopRefs = cons(ref smTopRefs)
                          else
                            smBotTbl[ref] = list(car(xy) cadr(xy) rot fpName val)
                            smBotRefs = cons(ref smBotRefs)
                          )
                        )
                        (chosen == "TH"
                          seenRefs[ref] = t
                          if( side == 'top then
                            thTopTbl[ref] = list(car(xy) cadr(xy) rot fpName val)
                            thTopRefs = cons(ref thTopRefs)
                          else
                            thBotTbl[ref] = list(car(xy) cadr(xy) rot fpName val)
                            thBotRefs = cons(ref thBotRefs)
                          )
                        )
                      )
                    )
                  )
                )
              )
            )
          )

          if( aborted then
            _abcRecordLastResult("pnp" nil ?outputDir resolvedDir ?stem stem
              ?warnings reverse(warnings) ?errors reverse(errors))
          else
            if( !_abcEnsureDir(resolvedDir) then
              errMsg = sprintf(nil "AB-Consult PnP Error: could not create output directory %s" resolvedDir)
              axlMsgPut("%s" errMsg)
              when( interactive
                axlUIConfirm(errMsg 'error)
              )
              _abcRecordLastResult("pnp" nil ?outputDir resolvedDir ?stem stem
                ?warnings reverse(warnings) ?errors list(errMsg))
            else
              catDefs = list(
                list("sm_top" "SMD" "Top"    smTopTbl smTopRefs)
                list("sm_bot" "SMD" "Bottom" smBotTbl smBotRefs)
                list("th_top" "THR" "Top"    thTopTbl thTopRefs)
                list("th_bot" "THR" "Bottom" thBotTbl thBotRefs)
              )
              writeOk = t
              writtenSummary = nil
              skippedSummary = nil
              generatedFiles = nil
              rowCounts = list(nil
                'sm_top length(smTopRefs)
                'sm_bot length(smBotRefs)
                'th_top length(thTopRefs)
                'th_bot length(thBotRefs)
              )

              foreach( cat catDefs
                suffix     = nth(0 cat)
                techLabel  = nth(1 cat)
                layerLabel = nth(2 cat)
                tbl        = nth(3 cat)
                refs       = nth(4 cat)
                if( length(refs) > 0 then
                  outFile = _abcJoinPath(resolvedDir if( stringp(stem) && stem != "" then strcat(stem "_" suffix ".txt") else strcat(suffix ".txt") ))
                  cnt = _abcPnpWriteCategoryFile(outFile techLabel layerLabel headerDesign dateStr boardUnits originLabel tbl refs)
                  if( cnt && isFile(outFile) && fileLength(outFile) > 0 then
                    writtenSummary = cons(sprintf(nil "%s (%d)" if( stringp(stem) && stem != "" then strcat(stem "_" suffix ".txt") else strcat(suffix ".txt") ) cnt) writtenSummary)
                    generatedFiles = cons(outFile generatedFiles)
                  else
                    errMsg = sprintf(nil "Failed to write %s" outFile)
                    errors = cons(errMsg errors)
                    writeOk = nil
                  )
                else
                  skippedSummary = cons(if( stringp(stem) && stem != "" then strcat(stem "_" suffix ".txt") else strcat(suffix ".txt") ) skippedSummary)
                )
              )

              generatedFiles = reverse(generatedFiles)
              if( !writeOk then
                _abcRecordLastResult("pnp" nil ?outputDir resolvedDir ?stem (if stem then stem else "")
                  ?generatedFiles generatedFiles ?warnings reverse(warnings) ?errors reverse(errors)
                  ?details list(nil 'headerDesign headerDesign 'rowCounts rowCounts))
              else
                writtenSummary = reverse(writtenSummary)
                skippedSummary = reverse(skippedSummary)
                axlMsgPut("AB-Consult PnP Export complete (%s, prefix=%s) -> %s" originLabel if( stringp(stem) && stem != "" then stem else "(none)" ) resolvedDir)
                if( writtenSummary then
                  axlMsgPut("  Written: %s" buildString(writtenSummary ", "))
                else
                  axlMsgPut("  Written: (none - 0 components exported)")
                )
                when( skippedSummary
                  axlMsgPut("  Skipped (0 components): %s" buildString(skippedSummary ", "))
                )
                when( excludedCount > 0
                  axlMsgPut("  Excluded (PNP_TYPE=NONE): %d" excludedCount)
                )
                when( attachedCount > 0
                  msg = sprintf(nil "Reminder: PNP_TYPE was attached to %d component(s). Save the .brd file to keep these classifications." attachedCount)
                  axlMsgPut("%s" msg)
                )
                _abcRecordLastResult("pnp" t ?outputDir resolvedDir ?stem stem
                  ?generatedFiles generatedFiles ?warnings reverse(warnings)
                  ?details list(nil 'headerDesign headerDesign 'originMode originMode
                    'excludedCount excludedCount 'attachedCount attachedCount 'rowCounts rowCounts))
              )
            )
          )
        )
      )
    )
  )
)

procedure( abcPnpExportCmd(@rest args)
  let( (parsed)
    parsed = _abcParseCliArgs(args)
    cond(
      (!parsed->ok
        _abcResetLastResult("pnp")
        _abcRecordLastResult("pnp" nil ?errors list(parsed->errMsg))
        axlMsgPut("AB-Consult PnP Error: %s" parsed->errMsg)
        nil
      )
      (parsed->interactive
        _abcPnpShowMainForm()
      )
      (t
        abcPnpRun(
          ?outputDir parsed->outputDir
          ?prefix parsed->prefix
          ?interactive nil
        )
      )
    )
  )
)

axlCmdRegister("abc_pnp_export" 'abcPnpExportCmd ?cmdType "interactive")
