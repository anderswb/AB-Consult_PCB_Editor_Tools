;=============================================================================
; AB-Consult - Artwork Setup Tool for Cadence PCB Editor 23.1
; Configures Artwork General Parameters (Gerber RS274X) and Film Control
; records from an editable external configuration file (artwork_films.cfg).
;=============================================================================

;-----------------------------------------------------------------------------
; Form & Config Helpers
;-----------------------------------------------------------------------------

procedure( _abcArtSanitizeFormLabel(str)
  let( (s i n ch out)
    s = _abcTrim(str)
    n = strlen(s)
    out = ""
    i = 1
    while( i <= n
      ch = substring(s i 1)
      cond(
        (member(ch '("\"" "\t" "\r" "\n")) nil)
        (member(ch '("(" ")")) out = strcat(out " "))
        (t out = strcat(out ch))
      )
      i++
    )
    _abcTrim(out)
  )
)

procedure( _abcArtSplitCsv(raw)
  let( (parts out item clean)
    parts = parseString(if(stringp(raw) then raw else "") ",")
    out = nil
    foreach( item parts
      clean = _abcTrim(item)
      when( clean != ""
        out = cons(clean out)
      )
    )
    reverse(out)
  )
)

procedure( _abcArtParseDomains(raw)
  let( (tokens out tok ltok sym)
    tokens = _abcArtSplitCsv(raw)
    out = nil
    foreach( tok tokens
      ltok = lowerCase(tok)
      sym = cond(
        (ltok == "ipc2581" 'ipc2581)
        (ltok == "pdf" 'pdf)
        (ltok == "artwork" 'artwork)
        (ltok == "visibility" 'visibility)
        (t nil)
      )
      when( sym && !member(sym out)
        out = cons(sym out)
      )
    )
    if( out then reverse(out) else '(ipc2581 pdf artwork visibility) )
  )
)

;-----------------------------------------------------------------------------
; External Configuration Resolver & INI Parser (artwork_films.cfg)
;-----------------------------------------------------------------------------

procedure( _abcArtResolveConfigPath(@optional (configFile nil))
  let( (explicit brdDir pkgRoot localCfg pkgCfg)
    explicit = _abcTrim(configFile)
    if( explicit != "" then
      explicit = _abcResolvePath(explicit _abcGetBrdDir())
      if( isFile(explicit) then
        list(explicit "Explicit")
      else
        axlMsgPut("AB-Consult Artwork Error: specified config file not found: %s" explicit)
        nil
      )
    else
      brdDir = _abcGetBrdDir()
      pkgRoot = _abcGetPackageRoot()
      localCfg = _abcResolvePath("artwork_films.cfg" brdDir)
      pkgCfg   = _abcResolvePath("config/artwork_films.cfg" pkgRoot)
      cond(
        (isFile(localCfg) list(localCfg "Local override"))
        (isFile(pkgCfg) list(pkgCfg "Package default"))
        (t
          axlMsgPut("AB-Consult Artwork Error: could not find artwork_films.cfg (checked %s and %s)." localCfg pkgCfg)
          nil
        )
      )
    )
  )
)

procedure( _abcArtMakeSection(secName)
  list(nil
    'name secName
    'type "static"
    'enabled t
    'silk nil
    'lineWidthMm nil
    'layers nil
    'vectorBasedPad t
    'shapeBoundingBoxMm 2.54
    'mirrored nil
    'suppressUnconnectPads nil
    'fullContact nil
    'rotation 0
    'xOffset 0.0
    'yOffset 0.0
    'domains '(ipc2581 pdf artwork visibility)
  )
)

procedure( _abcArtParseConfig(filePath)
  let( (port line trimmed firstChar secName curSec sections eqPos key val lkey
        parsedVal lineNo parseOk seenNames item)
    port = infile(filePath)
    if( !port then
      axlMsgPut("AB-Consult Artwork Error: could not open config file %s" filePath)
      nil
    else
      sections = nil
      curSec = nil
      seenNames = nil
      lineNo = 0
      parseOk = t
      unwindProtect(
        while( gets(line port)
          lineNo++
          trimmed = _abcTrim(line)
          when( trimmed != ""
            firstChar = substring(trimmed 1 1)
            unless( firstChar == "#" || firstChar == ";"
              cond(
                (firstChar == "[" && substring(trimmed strlen(trimmed) 1) == "]"
                  secName = _abcTrim(substring(trimmed 2 (strlen(trimmed) - 2)))
                  cond(
                    (secName == ""
                      axlMsgPut("AB-Consult Artwork Error: %s:%d empty section name." filePath lineNo)
                      parseOk = nil
                    )
                    (member(lowerCase(secName) seenNames)
                      axlMsgPut("AB-Consult Artwork Error: %s:%d duplicate section [%s]." filePath lineNo secName)
                      parseOk = nil
                    )
                    (t
                      when( curSec
                        curSec->layers = reverse(curSec->layers)
                        sections = cons(curSec sections)
                      )
                      seenNames = cons(lowerCase(secName) seenNames)
                      curSec = _abcArtMakeSection(secName)
                    )
                  )
                )
                (t
                  eqPos = nindex(trimmed "=")
                  if( null(eqPos) || null(curSec) then
                    axlMsgPut("AB-Consult Artwork Warning: %s:%d ignoring line outside section or missing '=': %s" filePath lineNo trimmed)
                  else
                    key = if( eqPos > 1 then _abcTrim(substring(trimmed 1 (eqPos - 1))) else "" )
                    val = if( eqPos < strlen(trimmed) then _abcTrim(substring(trimmed (eqPos + 1) (strlen(trimmed) - eqPos))) else "" )
                    lkey = lowerCase(key)
                    cond(
                      (lkey == "type"
                        parsedVal = lowerCase(val)
                        if( member(parsedVal '("static" "etch" "nclegend" "zctrl")) then
                          curSec->type = parsedVal
                        else
                          axlMsgPut("AB-Consult Artwork Warning: %s:%d unknown type '%s' in [%s]; using 'static'." filePath lineNo val curSec->name)
                        )
                      )
                      (lkey == "enabled"
                        curSec->enabled = _abcParseBool(val curSec->enabled)
                      )
                      (lkey == "silk"
                        curSec->silk = _abcParseBool(val curSec->silk)
                      )
                      (lkey == "line_width_mm"
                        parsedVal = _abcParseFloat(val)
                        if( parsedVal && parsedVal > 0.0 then
                          curSec->lineWidthMm = parsedVal
                        else
                          axlMsgPut("AB-Consult Artwork Warning: %s:%d invalid line_width_mm '%s' in [%s]." filePath lineNo val curSec->name)
                        )
                      )
                      (lkey == "layers"
                        foreach( item _abcArtSplitCsv(val)
                          curSec->layers = cons(item curSec->layers)
                        )
                      )
                      (lkey == "layer"
                        when( val != ""
                          curSec->layers = cons(val curSec->layers)
                        )
                      )
                      (lkey == "vector_based_pad"
                        curSec->vectorBasedPad = _abcParseBool(val curSec->vectorBasedPad)
                      )
                      (lkey == "shape_bounding_box_mm"
                        parsedVal = _abcParseFloat(val)
                        if( parsedVal && parsedVal >= 0.0 then
                          curSec->shapeBoundingBoxMm = parsedVal
                        else
                          axlMsgPut("AB-Consult Artwork Warning: %s:%d invalid shape_bounding_box_mm '%s'." filePath lineNo val)
                        )
                      )
                      (lkey == "mirrored"
                        curSec->mirrored = _abcParseBool(val curSec->mirrored)
                      )
                      (lkey == "suppress_unconnect_pads"
                        curSec->suppressUnconnectPads = _abcParseBool(val curSec->suppressUnconnectPads)
                      )
                      (lkey == "full_contact"
                        curSec->fullContact = _abcParseBool(val curSec->fullContact)
                      )
                      (lkey == "rotation"
                        parsedVal = _abcParseInt(val)
                        if( member(parsedVal '(0 90 180 270)) then
                          curSec->rotation = parsedVal
                        else
                          axlMsgPut("AB-Consult Artwork Warning: %s:%d invalid rotation '%s' (expected 0/90/180/270)." filePath lineNo val)
                        )
                      )
                      (lkey == "x_offset"
                        parsedVal = _abcParseFloat(val)
                        if( parsedVal then
                          curSec->xOffset = parsedVal
                        else
                          when( val != ""
                            axlMsgPut("AB-Consult Artwork Warning: %s:%d invalid x_offset '%s' in [%s]." filePath lineNo val curSec->name)
                          )
                        )
                      )
                      (lkey == "y_offset"
                        parsedVal = _abcParseFloat(val)
                        if( parsedVal then
                          curSec->yOffset = parsedVal
                        else
                          when( val != ""
                            axlMsgPut("AB-Consult Artwork Warning: %s:%d invalid y_offset '%s' in [%s]." filePath lineNo val curSec->name)
                          )
                        )
                      )
                      (lkey == "domains"
                        curSec->domains = _abcArtParseDomains(val)
                      )
                      (t
                        axlMsgPut("AB-Consult Artwork Warning: %s:%d unknown config key '%s' in [%s]." filePath lineNo key curSec->name)
                      )
                    )
                  )
                )
              )
            )
          )
        )
        when( port
          close(port)
          port = nil
        )
      )
      when( curSec
        curSec->layers = reverse(curSec->layers)
        sections = cons(curSec sections)
      )
      sections = reverse(sections)
      if( !parseOk || null(sections) then
        when( parseOk && null(sections)
          axlMsgPut("AB-Consult Artwork Error: no film sections found in %s" filePath)
        )
        nil
      else
        sections
      )
    )
  )
)

;-----------------------------------------------------------------------------
; General Parameters & Database Layer Helpers
;-----------------------------------------------------------------------------

procedure( _abcArtDefaultUnits()
  let( (uInfo uName)
    uInfo = axlDBGetDesignUnits()
    uName = if( uInfo && stringp(car(uInfo)) then lowerCase(car(uInfo)) else "millimeters" )
    if( member(uName '("mils" "inches")) then 'inches else 'mm )
  )
)

procedure( _abcArtNormalizeUnits(unitsArg)
  let( (s)
    cond(
      (null(unitsArg) _abcArtDefaultUnits())
      (unitsArg == 'mm || unitsArg == 'millimeters 'mm)
      (unitsArg == 'inches || unitsArg == 'inch 'inches)
      (t
        s = lowerCase(_abcTrim(unitsArg))
        cond(
          (s == "" _abcArtDefaultUnits())
          (member(s '("mm" "millimeters" "millimeter" "metric")) 'mm)
          (member(s '("in" "inch" "inches" "english")) 'inches)
          (t 'invalid)
        )
      )
    )
  )
)

procedure( _abcArtReadFilmSize(candidatePaths)
  let( (found p port line trimmed rest toks)
    found = nil
    foreach( p candidatePaths
      when( !found && isFile(p)
        port = infile(p)
        when( port
          unwindProtect(
            while( !found && gets(line port)
              trimmed = _abcTrim(line)
              when( strlen(trimmed) >= 9 && upperCase(substring(trimmed 1 9)) == "FILM-SIZE"
                rest = _abcTrim(substring(trimmed 10 (strlen(trimmed) - 9)))
                toks = parseString(rest " \t")
                when( length(toks) == 2 && _abcParseFloat(car(toks)) && _abcParseFloat(cadr(toks))
                  found = sprintf(nil "%s %s" car(toks) cadr(toks))
                )
              )
            )
            when( port
              close(port)
              port = nil
            )
          )
        )
      )
    )
    if( found then found else "2400000 1600000" )
  )
)

procedure( _abcArtWriteArtParamFile(filePath unitsTok fmtInt fmtDec filmSize)
  let( (port ok)
    port = outfile(filePath "w")
    if( !port then
      axlMsgPut("AB-Consult Artwork Error: could not write %s" filePath)
      nil
    else
      ok = unwindProtect(
        progn(
          fprintf(port "DEVICE-TYPE           GERBER_RS274X\n")
          fprintf(port "OUTPUT-UNITS          %s\n" unitsTok)
          fprintf(port "FILM-SIZE             %s\n" filmSize)
          fprintf(port "FORMAT                %d.%d\n" fmtInt fmtDec)
          fprintf(port "ABORT-ON-ERROR        NO\n")
          fprintf(port "SCALE                 1\n")
          fprintf(port "SUPPRESS-LEAD-ZEROES  YES\n")
          fprintf(port "SUPPRESS-TRAIL-ZEROES NO\n")
          fprintf(port "SUPPRESS-EQUAL        YES\n")
          fprintf(port "UNDEF-APT-CONT        NO\n")
          t
        )
        when( port
          close(port)
          port = nil
        )
      )
      ok && isFile(filePath)
    )
  )
)

procedure( _abcArtApplyGeneralParams(outDir brdDir unitsSym fmtInt fmtDec prefixMode artPrefix)
  let( (primaryPath brdArtPath candidates filmSize unitsTok writeOk design addRes warnList errMsg)
    warnList = nil
    if( !_abcEnsureDir(outDir) then
      errMsg = sprintf(nil "AB-Consult Artwork Error: could not create directory %s for art_param.txt" outDir)
      axlMsgPut("%s" errMsg)
      list(nil nil warnList errMsg)
    else
      primaryPath = _abcJoinPath(outDir "art_param.txt")
      brdArtPath  = _abcJoinPath(brdDir "art_param.txt")
      candidates = if( primaryPath == brdArtPath then
        list(primaryPath)
      else
        list(primaryPath brdArtPath)
      )
      filmSize = _abcArtReadFilmSize(candidates)
      unitsTok = if( unitsSym == 'inches then "INCHES" else "MM" )
      writeOk = _abcArtWriteArtParamFile(primaryPath unitsTok fmtInt fmtDec filmSize)
      when( writeOk && primaryPath != brdArtPath && isFile(brdArtPath)
        unless( _abcArtWriteArtParamFile(brdArtPath unitsTok fmtInt fmtDec filmSize)
          let( (wMsg)
            wMsg = sprintf(nil "Could not update existing secondary art_param.txt at %s." brdArtPath)
            axlMsgPut("AB-Consult Artwork Warning: %s" wMsg)
            warnList = cons(wMsg warnList)
          )
        )
      )
      if( !writeOk then
        list(nil nil reverse(warnList) sprintf(nil "Failed to write %s." primaryPath))
      else
        design = axlDBGetDesign()
        cond(
          (prefixMode == 'clear
            axlDBDeleteProp(design list("ARTWORK_PREFIX"))
            axlDBRefreshId(design)
            list(t primaryPath reverse(warnList) nil)
          )
          (prefixMode == 'set
            addRes = axlDBAddProp(design list("ARTWORK_PREFIX" artPrefix))
            axlDBRefreshId(design)
            if( addRes && car(addRes) then
              list(t primaryPath reverse(warnList) nil)
            else
              errMsg = sprintf(nil "AB-Consult Artwork Error: axlDBAddProp rejected ARTWORK_PREFIX=%L." artPrefix)
              axlMsgPut("%s" errMsg)
              list(nil nil reverse(warnList) errMsg)
            )
          )
          (t
            list(t primaryPath reverse(warnList) nil)
          )
        )
      )
    )
  )
)

procedure( _abcArtResolveValidLayer(layerSpec)
  let( (clean upper)
    clean = _abcTrim(layerSpec)
    if( clean == "" then
      nil
    else
      upper = upperCase(clean)
      if( nindex(clean "/") then
        cond(
          (axlIsLayer(upper) upper)
          (axlIsLayer(clean) clean)
          (t nil)
        )
      else
        cond(
          (axlGetParam(strcat("paramLayerGroup:" upper)) upper)
          (axlGetParam(strcat("paramLayerGroup:" clean)) clean)
          (t nil)
        )
      )
    )
  )
)

procedure( _abcArtGetNcLegendLayers()
  let( (grp out layer)
    grp = axlGetParam("paramLayerGroup:MANUFACTURING")
    out = nil
    when( grp && grp->groupMembers
      foreach( layer grp->groupMembers
        when( nindex(upperCase(layer) "NCLEGEND")
          out = cons(layer out)
        )
      )
    )
    reverse(out)
  )
)

procedure( _abcArtSplitNonEmptyZCtrl(zctrlSubs)
  _abcWithSavedState(
    lambda( ()
      let( (nonEmpty empty sub fullLayer objs o)
        axlClearSelSet()
        axlSetFindFilter(
          ?enabled '("NOALL" "TEXT" "LINES" "SHAPES" "FIGURES" "GROUPS")
          ?onButtons '("TEXT" "LINES" "SHAPES" "FIGURES" "GROUPS")
        )
        nonEmpty = nil
        empty = nil
        foreach( sub zctrlSubs
          fullLayer = strcat("MANUFACTURING/" sub)
          axlClearSelSet()
          axlVisibleDesign(nil)
          axlVisibleLayer(fullLayer t)
          axlAddSelectAll()
          objs = setof(o axlGetSelSet() (null(o->layer) || upperCase(o->layer) == upperCase(fullLayer)))
          if( objs then
            nonEmpty = cons(sub nonEmpty)
          else
            empty = cons(sub empty)
          )
        )
        list(reverse(nonEmpty) reverse(empty))
      )
    )
  )
)

procedure( _abcArtPickTempFilmName(oldFilms plannedFilms)
  let( (used base cand idx)
    used = append(oldFilms mapcar(lambda((pf) pf->name) plannedFilms))
    base = "__abc_tmp_film__"
    cand = base
    idx = 1
    while( member(cand used)
      cand = sprintf(nil "%s%d" base idx)
      idx++
    )
    cand
  )
)

procedure( _abcArtSnapshotFilms(filmNames)
  let( (snaps fname fObj off doms)
    snaps = nil
    foreach( fname filmNames
      fObj = axlGetParam(strcat("artwork:" fname))
      when( fObj
        off = fObj->offset
        doms = if( fObj->domains then
          mapcar(lambda((d) if( stringp(d) then stringToSymbol(lowerCase(d)) else d )) fObj->domains)
        else
          '(ipc2581 pdf artwork visibility)
        )
        snaps = cons(list(nil
          'name fname
          'negative fObj->negative
          'undefineLineWidth fObj->undefineLineWidth
          'sequence fObj->sequence
          'rotation fObj->rotation
          'xOffset (if off && car(off) then float(car(off)) else 0.0)
          'yOffset (if off && cadr(off) then float(cadr(off)) else 0.0)
          'shapeBoundingBox fObj->shapeBoundingBox
          'mirrored fObj->mirrored
          'fullContact fObj->fullContact
          'suppressUnconnectPads fObj->suppressUnconnectPads
          'drawMissingPadApertures fObj->drawMissingPadApertures
          'useApertureRotation fObj->useApertureRotation
          'suppressShapeFill fObj->suppressShapeFill
          'vectorBasedPad fObj->vectorBasedPad
          'drawHolesOnly fObj->drawHolesOnly
          'domains doms
          'ipc2581 (if fObj->ipc2581 then copy(fObj->ipc2581) else '())
          'layers (if fObj->groupMembers then copy(fObj->groupMembers) else nil)
        ) snaps)
      )
    )
    reverse(snaps)
  )
)

procedure( _abcArtRestoreFilmSnapshots(snapshots createdNewFilms)
  let( (fn snap fObj)
    foreach( fn createdNewFilms
      fObj = axlGetParam(strcat("artwork:" fn))
      when( fObj
        errset(axlDeleteObject(fObj) nil)
      )
    )
    foreach( snap snapshots
      errset(
        axlFilmCreate(snap->name
          ?negative snap->negative
          ?undefineLineWidth snap->undefineLineWidth
          ?sequence snap->sequence
          ?rotation snap->rotation
          ?xOffset snap->xOffset
          ?yOffset snap->yOffset
          ?shapeBoundingBox snap->shapeBoundingBox
          ?mirrored snap->mirrored
          ?fullContact snap->fullContact
          ?suppressUnconnectPads snap->suppressUnconnectPads
          ?drawMissingPadApertures snap->drawMissingPadApertures
          ?useApertureRotation snap->useApertureRotation
          ?suppressShapeFill snap->suppressShapeFill
          ?vectorBasedPad snap->vectorBasedPad
          ?drawHolesOnly snap->drawHolesOnly
          ?domains snap->domains
          ?ipc2581 snap->ipc2581
          ?layers snap->layers
        )
        nil
      )
    )
  )
)

;-----------------------------------------------------------------------------
; Core Artwork Setup Runner (Decoupled Headless + Interactive API)
;-----------------------------------------------------------------------------

procedure( abcArtworkRun(@key (defaultLineWidth 0.1) (silkLineWidth 0.15) (units nil)
                              (formatInt 3) (formatDec 5) (prefix nil)
                              (replaceExisting t) (films nil) (configFile nil)
                              (outputDir nil) (interactive nil))
  let( (design defLwMm silkLwMm unitsSym unitsLabel fmtInt fmtDec
        dirCheck outDir brdDir prefixMode trimmedPfx normStem stemCheck artPrefix effectiveStem
        cfgInfo cfgPath cfgSource sections selectedSections
        requestedNames lowerSecNames knownLower reqName
        etchLayers ncLayers zctrlLayers zctrlSplit nonEmptyZCtrl skippedEmptyZCtrl missingZCtrl
        plannedFilms skippedEmptyFilms missingSubclasses missingNcLegend
        sec secType rawLayers idx layer layerSpec resolvedLayer validLayers filmName widthMm widthDb
        pf oldFilms oldSnapshots tmpFilmName seq sbbDb domainsVal filmOk createdCount preservedCount
        createdNewFilms rollbackNeeded tmpParam
        genRes artParamPath plannedFilmNames filmsSummary skippedSubMsg
        warnings errors errMsg warnMsg unitsOk filmsArgOk s f item sub)

    _abcResetLastResult("artwork_setup")
    warnings = nil
    errors = nil
    design = axlDBGetDesign()
    defLwMm  = _abcParseFloat(defaultLineWidth)
    silkLwMm = _abcParseFloat(silkLineWidth)
    unitsSym = _abcArtNormalizeUnits(units)
    fmtInt   = _abcParseInt(formatInt)
    fmtDec   = _abcParseInt(formatDec)
    dirCheck = _abcValidateOutputDir(outputDir)

    unitsOk = unitsSym != 'invalid
    filmsArgOk = (null(films) || films == 'none || listp(films))

    ; Determine ARTWORK_PREFIX behavior: nil preserves, "" clears, non-empty normalizes & sets <stem>_
    prefixMode = 'preserve
    artPrefix = nil
    stemCheck = list(t nil)
    when( prefix != nil
      trimmedPfx = _abcTrim(prefix)
      if( trimmedPfx == "" then
        prefixMode = 'clear
      else
        prefixMode = 'set
        normStem = _abcNormalizeBaseStem(trimmedPfx)
        stemCheck = _abcValidateStem(normStem ?allowDot t ?allowPercent nil)
        when( car(stemCheck)
          artPrefix = strcat(normStem "_")
        )
      )
    )

    errMsg = cond(
      (!design
        "AB-Consult Artwork Error: no active design open."
      )
      (null(defLwMm) || defLwMm <= 0.0
        sprintf(nil "AB-Consult Artwork Error: defaultLineWidth must be > 0 (got %L)." defaultLineWidth)
      )
      (null(silkLwMm) || silkLwMm <= 0.0
        sprintf(nil "AB-Consult Artwork Error: silkLineWidth must be > 0 (got %L)." silkLineWidth)
      )
      (!unitsOk
        sprintf(nil "AB-Consult Artwork Error: unsupported units %L (expected 'mm, 'inches, or nil)." units)
      )
      (null(fmtInt) || fmtInt < 0 || fmtInt > 5
        sprintf(nil "AB-Consult Artwork Error: formatInt must be an integer 0..5 (got %L)." formatInt)
      )
      (null(fmtDec) || fmtDec < 0 || fmtDec > 6
        sprintf(nil "AB-Consult Artwork Error: formatDec must be an integer 0..6 (got %L)." formatDec)
      )
      (!filmsArgOk
        sprintf(nil "AB-Consult Artwork Error: films must be a list of section names, 'none, or nil (got %L)." films)
      )
      (!car(dirCheck)
        sprintf(nil "AB-Consult Artwork Error: %s" cadr(dirCheck))
      )
      (!car(stemCheck)
        sprintf(nil "AB-Consult Artwork Error: %s" cadr(stemCheck))
      )
      (t nil)
    )

    if( errMsg then
      axlMsgPut("%s" errMsg)
      when( interactive
        axlUIConfirm(errMsg 'error)
      )
      _abcRecordLastResult("artwork_setup" nil ?errors list(errMsg))
    else
      brdDir = _abcGetBrdDir()
      outDir = _abcResolveOutputDir(outputDir brdDir)
      effectiveStem = cond(
        (prefixMode == 'set normStem)
        (prefixMode == 'clear _abcNormalizeBaseStem(_abcGetDesignName()))
        (t _abcResolveBaseStem(nil design))
      )

      cfgInfo = _abcArtResolveConfigPath(configFile)
      if( !cfgInfo then
        errMsg = "AB-Consult Artwork Error: could not locate artwork_films.cfg."
        _abcRecordLastResult("artwork_setup" nil ?outputDir outDir ?stem effectiveStem ?errors list(errMsg))
      else
        cfgPath = car(cfgInfo)
        cfgSource = cadr(cfgInfo)
        sections = _abcArtParseConfig(cfgPath)
        if( !sections then
          errMsg = sprintf(nil "AB-Consult Artwork Error: failed to parse %s." cfgPath)
          _abcRecordLastResult("artwork_setup" nil ?outputDir outDir ?stem effectiveStem ?errors list(errMsg))
        else
          cond(
            (films == 'none
              selectedSections = nil
            )
            (films && listp(films)
              requestedNames = mapcar(lambda((f) lowerCase(_abcTrim(f))) films)
              knownLower = mapcar(lambda((s) lowerCase(s->name)) sections)
              foreach( reqName films
                unless( member(lowerCase(_abcTrim(reqName)) knownLower)
                  warnMsg = sprintf(nil "Requested film section '%s' not found in %s." _abcTrim(reqName) cfgPath)
                  axlMsgPut("AB-Consult Artwork Warning: %s" warnMsg)
                  warnings = cons(warnMsg warnings)
                )
              )
              selectedSections = setof(s sections member(lowerCase(s->name) requestedNames))
            )
            (t
              selectedSections = setof(s sections s->enabled)
            )
          )

          plannedFilms = nil
          skippedEmptyFilms = nil
          missingSubclasses = nil
          missingNcLegend = nil
          skippedEmptyZCtrl = nil
          missingZCtrl = nil
          etchLayers = nil
          ncLayers = nil
          zctrlLayers = nil

          foreach( sec selectedSections
            secType = sec->type
            widthMm = cond(
              (numberp(sec->lineWidthMm) sec->lineWidthMm)
              (sec->silk silkLwMm)
              (t defLwMm)
            )
            widthDb = axlMKSConvert(float(widthMm) "mm")
            sbbDb = axlMKSConvert(float(sec->shapeBoundingBoxMm) "mm")
            domainsVal = if( sec->domains then sec->domains else '(ipc2581 pdf artwork visibility) )

            cond(
              (secType == "etch"
                etchLayers = _abcGetEtchLayers()
                if( null(etchLayers) then
                  skippedEmptyFilms = cons(sec->name skippedEmptyFilms)
                else
                  idx = 0
                  foreach( layer etchLayers
                    idx++
                    filmName = sprintf(nil "%02d_%s" idx layer)
                    validLayers = nil
                    foreach( layerSpec sec->layers
                      rawLayers = _abcReplaceToken(layerSpec "{LAYER}" layer)
                      resolvedLayer = _abcArtResolveValidLayer(rawLayers)
                      if( resolvedLayer then
                        validLayers = cons(resolvedLayer validLayers)
                      else
                        missingSubclasses = cons(list(filmName rawLayers) missingSubclasses)
                      )
                    )
                    validLayers = reverse(validLayers)
                    if( validLayers then
                      plannedFilms = cons(list(nil
                        'name filmName
                        'layers validLayers
                        'widthMm widthMm
                        'widthDb widthDb
                        'sbbDb sbbDb
                        'sec sec
                        'domains domainsVal
                      ) plannedFilms)
                    else
                      skippedEmptyFilms = cons(filmName skippedEmptyFilms)
                    )
                  )
                )
              )
              (secType == "nclegend"
                ncLayers = _abcArtGetNcLegendLayers()
                if( null(ncLayers) then
                  missingNcLegend = t
                else
                  foreach( layer ncLayers
                    filmName = layer
                    validLayers = nil
                    foreach( layerSpec sec->layers
                      rawLayers = _abcReplaceToken(layerSpec "{LAYER}" layer)
                      resolvedLayer = _abcArtResolveValidLayer(rawLayers)
                      if( resolvedLayer then
                        validLayers = cons(resolvedLayer validLayers)
                      else
                        missingSubclasses = cons(list(filmName rawLayers) missingSubclasses)
                      )
                    )
                    validLayers = reverse(validLayers)
                    if( validLayers then
                      plannedFilms = cons(list(nil
                        'name filmName
                        'layers validLayers
                        'widthMm widthMm
                        'widthDb widthDb
                        'sbbDb sbbDb
                        'sec sec
                        'domains domainsVal
                      ) plannedFilms)
                    else
                      skippedEmptyFilms = cons(filmName skippedEmptyFilms)
                    )
                  )
                )
              )
              (secType == "zctrl"
                zctrlLayers = _abcGetZCtrlSubclasses()
                if( null(zctrlLayers) then
                  missingZCtrl = t
                else
                  zctrlSplit = _abcArtSplitNonEmptyZCtrl(zctrlLayers)
                  nonEmptyZCtrl = car(zctrlSplit)
                  foreach( sub cadr(zctrlSplit)
                    skippedEmptyZCtrl = cons(strcat("MANUFACTURING/" sub) skippedEmptyZCtrl)
                  )
                  foreach( layer nonEmptyZCtrl
                    filmName = layer
                    validLayers = nil
                    foreach( layerSpec sec->layers
                      rawLayers = _abcReplaceToken(layerSpec "{LAYER}" layer)
                      resolvedLayer = _abcArtResolveValidLayer(rawLayers)
                      if( resolvedLayer then
                        validLayers = cons(resolvedLayer validLayers)
                      else
                        missingSubclasses = cons(list(filmName rawLayers) missingSubclasses)
                      )
                    )
                    validLayers = reverse(validLayers)
                    if( validLayers then
                      plannedFilms = cons(list(nil
                        'name filmName
                        'layers validLayers
                        'widthMm widthMm
                        'widthDb widthDb
                        'sbbDb sbbDb
                        'sec sec
                        'domains domainsVal
                      ) plannedFilms)
                    else
                      skippedEmptyFilms = cons(filmName skippedEmptyFilms)
                    )
                  )
                )
              )
              (t
                filmName = sec->name
                validLayers = nil
                foreach( layerSpec sec->layers
                  resolvedLayer = _abcArtResolveValidLayer(layerSpec)
                  if( resolvedLayer then
                    validLayers = cons(resolvedLayer validLayers)
                  else
                    missingSubclasses = cons(list(filmName layerSpec) missingSubclasses)
                  )
                )
                validLayers = reverse(validLayers)
                if( validLayers then
                  plannedFilms = cons(list(nil
                    'name filmName
                    'layers validLayers
                    'widthMm widthMm
                    'widthDb widthDb
                    'sbbDb sbbDb
                    'sec sec
                    'domains domainsVal
                  ) plannedFilms)
                else
                  skippedEmptyFilms = cons(filmName skippedEmptyFilms)
                )
              )
            )
          )

          plannedFilms = reverse(plannedFilms)
          skippedEmptyFilms = reverse(skippedEmptyFilms)
          missingSubclasses = reverse(missingSubclasses)
          skippedEmptyZCtrl = reverse(skippedEmptyZCtrl)

          if( replaceExisting && null(plannedFilms) then
            errMsg = "AB-Consult Artwork Error: zero valid films resolved; existing films were left untouched."
            axlMsgPut("%s" errMsg)
            when( skippedEmptyZCtrl
              axlMsgPut("  Note: skipped %d empty Z-CTRL subclass(es) with zero geometry: %s"
                length(skippedEmptyZCtrl) buildString(skippedEmptyZCtrl ", "))
            )
            when( missingZCtrl
              axlMsgPut("  Note: no MANUFACTURING/Z-CTRL_* subclasses found; impedance control films skipped.")
            )
            when( missingNcLegend
              warnMsg = "No MANUFACTURING/NCLEGEND* subclass found on board."
              axlMsgPut("  Warning: %s" warnMsg)
              warnings = cons(warnMsg warnings)
              when( interactive
                axlUIConfirm("No drill legend (MANUFACTURING/NCLEGEND*) found on board.\nPlease generate a drill drawing!" 'warn)
              )
            )
            _abcRecordLastResult("artwork_setup" nil ?outputDir outDir ?stem effectiveStem
              ?warnings reverse(warnings) ?errors list(errMsg))
          else
            oldFilms = copy(axlGetParam("artwork")->groupMembers)
            oldSnapshots = if( replaceExisting && oldFilms then _abcArtSnapshotFilms(oldFilms) else nil )
            tmpFilmName = nil
            createdNewFilms = nil
            filmOk = t
            rollbackNeeded = nil

            unwindProtect(
              progn(
                when( replaceExisting && oldFilms
                  tmpFilmName = _abcArtPickTempFilmName(oldFilms plannedFilms)
                  if( !axlFilmCreate(tmpFilmName ?layers nil ?domains '(artwork)) then
                    errMsg = "AB-Consult Artwork Error: failed to create temporary placeholder film."
                    axlMsgPut("%s" errMsg)
                    errors = cons(errMsg errors)
                    filmOk = nil
                  else
                    rollbackNeeded = t
                    foreach( f oldFilms
                      axlDeleteObject(axlGetParam(strcat("artwork:" f)))
                    )
                  )
                )

                when( filmOk
                  seq = 0
                  createdCount = 0
                  filmsSummary = nil
                  foreach( pf plannedFilms
                    when( filmOk
                      seq++
                      sec = pf->sec
                      if( axlFilmCreate(pf->name
                            ?negative nil
                            ?undefineLineWidth pf->widthDb
                            ?sequence min(seq 255)
                            ?rotation sec->rotation
                            ?xOffset float(sec->xOffset)
                            ?yOffset float(sec->yOffset)
                            ?shapeBoundingBox pf->sbbDb
                            ?mirrored sec->mirrored
                            ?fullContact sec->fullContact
                            ?suppressUnconnectPads sec->suppressUnconnectPads
                            ?drawMissingPadApertures nil
                            ?useApertureRotation nil
                            ?suppressShapeFill nil
                            ?vectorBasedPad sec->vectorBasedPad
                            ?drawHolesOnly nil
                            ?domains pf->domains
                            ?ipc2581 '()
                            ?layers pf->layers) then
                        createdCount++
                        createdNewFilms = cons(pf->name createdNewFilms)
                        filmsSummary = cons(sprintf(nil "%s (%d layers, %.2fmm)" pf->name length(pf->layers) pf->widthMm) filmsSummary)
                      else
                        errMsg = sprintf(nil "AB-Consult Artwork Error: axlFilmCreate failed for '%s'." pf->name)
                        axlMsgPut("%s" errMsg)
                        errors = cons(errMsg errors)
                        filmOk = nil
                      )
                    )
                  )
                )

                when( filmOk
                  rollbackNeeded = nil
                )
              )
              progn(
                when( rollbackNeeded && oldSnapshots
                  _abcArtRestoreFilmSnapshots(oldSnapshots createdNewFilms)
                )
                when( tmpFilmName
                  tmpParam = axlGetParam(strcat("artwork:" tmpFilmName))
                  when( tmpParam
                    errset(axlDeleteObject(tmpParam) nil)
                  )
                )
                when( (replaceExisting && oldFilms) || createdCount > 0
                  axlVisibleUpdate(t)
                )
              )
            )

            if( !filmOk then
              when( interactive
                axlUIConfirm("Artwork film creation failed; pre-existing films were restored." 'error)
              )
              _abcRecordLastResult("artwork_setup" nil ?outputDir outDir ?stem effectiveStem
                ?warnings reverse(warnings) ?errors reverse(errors))
            else
              genRes = _abcArtApplyGeneralParams(outDir brdDir unitsSym fmtInt fmtDec prefixMode artPrefix)
              if( !car(genRes) then
                when( cadr(cdr(cdr(genRes)))
                  errors = cons(cadr(cdr(cdr(genRes))) errors)
                )
                foreach( w nth(2 genRes)
                  warnings = cons(w warnings)
                )
                when( interactive
                  axlUIConfirm("Failed to apply Artwork General Parameters. Check command window for details." 'error)
                )
                _abcRecordLastResult("artwork_setup" nil ?outputDir outDir ?stem effectiveStem
                  ?warnings reverse(warnings) ?errors reverse(errors))
              else
                artParamPath = cadr(genRes)
                foreach( w nth(2 genRes)
                  warnings = cons(w warnings)
                )
                unitsLabel = if( unitsSym == 'inches then "Inches" else "Millimeters" )
                filmsSummary = reverse(filmsSummary)
                plannedFilmNames = mapcar(lambda((pf) pf->name) plannedFilms)
                preservedCount = if( replaceExisting then
                  0
                else
                  length(setof(f oldFilms !member(f plannedFilmNames)))
                )

                axlMsgPut("AB-Consult Artwork Setup complete")
                axlMsgPut("  Config (%s): %s" cfgSource cfgPath)
                axlMsgPut("  General Parameters: Gerber RS274X | Units=%s | Format=%d.%d | Suppress=Leading,Equal | Prefix=%L -> %s"
                  unitsLabel fmtInt fmtDec
                  cond(
                    (prefixMode == 'set artPrefix)
                    (prefixMode == 'clear "")
                    (t _abcGetArtworkPrefix(axlDBGetDesign()))
                  )
                  artParamPath)
                if( filmsSummary then
                  axlMsgPut("  Films created/updated (%d): %s" createdCount buildString(filmsSummary ", "))
                else
                  axlMsgPut("  Films created/updated: 0 (General Parameters updated)")
                )
                if( replaceExisting then
                  axlMsgPut("  Replaced pre-existing films: %d" length(oldFilms))
                else
                  axlMsgPut("  Preserved unrelated existing films: %d" preservedCount)
                )
                when( missingSubclasses
                  axlMsgPut("  Note: skipped %d missing subclass reference(s):" length(missingSubclasses))
                  foreach( item missingSubclasses
                    skippedSubMsg = sprintf(nil "    - %s: omitted missing layer %s" car(item) cadr(item))
                    axlMsgPut("%s" skippedSubMsg)
                  )
                )
                when( skippedEmptyFilms
                  warnMsg = sprintf(nil "Skipped %d film(s) with zero existing subclasses: %s"
                    length(skippedEmptyFilms) buildString(skippedEmptyFilms ", "))
                  axlMsgPut("  Warning: %s" warnMsg)
                  warnings = cons(warnMsg warnings)
                )
                when( missingNcLegend
                  warnMsg = "No MANUFACTURING/NCLEGEND* subclass found; drill legend film skipped."
                  axlMsgPut("  Warning: %s" warnMsg)
                  warnings = cons(warnMsg warnings)
                )
                when( skippedEmptyZCtrl
                  axlMsgPut("  Note: skipped %d empty Z-CTRL subclass(es) with zero geometry: %s"
                    length(skippedEmptyZCtrl) buildString(skippedEmptyZCtrl ", "))
                )
                when( missingZCtrl
                  axlMsgPut("  Note: no MANUFACTURING/Z-CTRL_* subclasses found; impedance control films skipped.")
                )
                axlMsgPut("  Reminder: save the .brd file to persist Film Control records and prefix settings.")

                when( missingNcLegend && interactive
                  axlUIConfirm("No drill legend (MANUFACTURING/NCLEGEND*) found on board.\nPlease generate a drill drawing!" 'warn)
                )

                _abcRecordLastResult("artwork_setup" t
                  ?outputDir outDir
                  ?stem effectiveStem
                  ?generatedFiles list(artParamPath)
                  ?warnings reverse(warnings)
                  ?details list(nil
                    'filmCount createdCount
                    'films plannedFilmNames
                    'replacedCount (if replaceExisting then length(oldFilms) else 0)
                    'preservedCount preservedCount
                    'missingSubclasses missingSubclasses
                    'skippedEmptyFilms skippedEmptyFilms
                    'missingNcLegend missingNcLegend
                    'artParamPath artParamPath
                  )
                )
              )
            )
          )
        )
      )
    )
  )
)

;-----------------------------------------------------------------------------
; Dynamic Inline Modal Form (finline.il rules)
;-----------------------------------------------------------------------------

procedure( _abcArtBuildMainFormDefn(sections)
  let( (nSec rows filmsGrpH yOpt yCfg yBtn formH lines idx sec label fName col row x y)
    nSec = length(sections)
    rows = if( nSec > 0 then ((nSec + 1) / 2) else 1 )
    filmsGrpH = 6 + (rows * 2)
    yOpt = 20 + filmsGrpH + 1
    yCfg = yOpt + 2
    yBtn = yOpt + 4
    formH = yBtn + 4

    lines = list(
      "\tFILE_TYPE=FORM_DEFN VERSION=2"
      "\tFORM"
      "\tFIXED"
      sprintf(nil "\tPORT 64 %d" formH)
      "\tHEADER \"AB-Consult - Artwork Setup\""
      "\tTILE"
      "\tGROUP \"General Parameters - Gerber RS274X\""
      "\tFLOC 2 1"
      "\tFSIZE 60 13"
      "\tENDGROUP"
      "\tTEXT \"Output Units:\""
      "\tFLOC 4 3"
      "\tENDTEXT"
      "\tFIELD units_mm"
      "\tFLOC 20 3"
      "\tCHECKLIST \"Millimeters\" \"units_grp\""
      "\tENDFIELD"
      "\tFIELD units_in"
      "\tFLOC 38 3"
      "\tCHECKLIST \"Inches\" \"units_grp\""
      "\tENDFIELD"
      "\tTEXT \"Coordinate Format:\""
      "\tFLOC 4 5"
      "\tENDTEXT"
      "\tTEXT \"Int:\""
      "\tFLOC 24 5"
      "\tENDTEXT"
      "\tFIELD fmt_int"
      "\tFLOC 29 5"
      "\tINTFILLIN 3 1"
      "\tMIN 0"
      "\tMAX 5"
      "\tENDFIELD"
      "\tTEXT \"Dec:\""
      "\tFLOC 37 5"
      "\tENDTEXT"
      "\tFIELD fmt_dec"
      "\tFLOC 43 5"
      "\tINTFILLIN 3 1"
      "\tMIN 0"
      "\tMAX 6"
      "\tENDFIELD"
      "\tTEXT \"Filename Prefix:\""
      "\tFLOC 4 7"
      "\tENDTEXT"
      "\tFIELD prefix"
      "\tFLOC 20 7"
      "\tSTRFILLIN 38 128"
      "\tENDFIELD"
      "\tTEXT \"Output Dir:\""
      "\tFLOC 4 9"
      "\tENDTEXT"
      "\tFIELD output_dir"
      "\tFLOC 20 9"
      "\tSTRFILLIN 27 512"
      "\tENDFIELD"
      "\tFIELD browse_btn"
      "\tFLOC 50 9"
      "\tMENUBUTTON \"Browse...\" 10 3"
      "\tENDFIELD"
      "\tTEXT \"Defaults: Abort film | Suppress Leading Zeroes & Equal Coords\""
      "\tFLOC 4 11"
      "\tENDTEXT"
      "\tGROUP \"Undefined Line Width - mm\""
      "\tFLOC 2 15"
      "\tFSIZE 60 4"
      "\tENDGROUP"
      "\tTEXT \"Default mm:\""
      "\tFLOC 4 17"
      "\tENDTEXT"
      "\tFIELD def_lw"
      "\tFLOC 18 17"
      "\tSTRFILLIN 8 16"
      "\tENDFIELD"
      "\tTEXT \"Silkscreen mm:\""
      "\tFLOC 31 17"
      "\tENDTEXT"
      "\tFIELD silk_lw"
      "\tFLOC 48 17"
      "\tSTRFILLIN 8 16"
      "\tENDFIELD"
      "\tGROUP \"Films\""
      "\tFLOC 2 20"
      sprintf(nil "\tFSIZE 60 %d" filmsGrpH)
      "\tENDGROUP"
      "\tFIELD sel_all_btn"
      "\tFLOC 4 22"
      "\tMENUBUTTON \"Select All\" 12 3"
      "\tENDFIELD"
      "\tFIELD sel_none_btn"
      "\tFLOC 18 22"
      "\tMENUBUTTON \"Select None\" 12 3"
      "\tENDFIELD"
    )

    idx = 0
    foreach( sec sections
      fName = sprintf(nil "film_%d" idx)
      label = cond(
        (sec->type == "etch" "Etch layers - all stackup")
        (sec->type == "nclegend" "NC Legend - all NCLEGEND")
        (sec->type == "zctrl" "Impedance Ctrl - Z-CTRL")
        (t _abcArtSanitizeFormLabel(sec->name))
      )
      when( strlen(label) > 25
        label = substring(label 1 25)
      )
      col = mod(idx 2)
      row = idx / 2
      x = if( col == 0 then 4 else 33 )
      y = 25 + (row * 2)
      lines = append(lines list(
        sprintf(nil "\tFIELD %s" fName)
        sprintf(nil "\tFLOC %d %d" x y)
        sprintf(nil "\tCHECKLIST \"%s\"" label)
        "\tENDFIELD"
      ))
      idx++
    )

    lines = append(lines list(
      "\tFIELD replace_all"
      sprintf(nil "\tFLOC 2 %d" yOpt)
      "\tCHECKLIST \"Replace all existing films\""
      "\tENDFIELD"
      "\tTEXT \"Config:\""
      sprintf(nil "\tFLOC 2 %d" yCfg)
      "\tENDTEXT"
      "\tTEXT"
      sprintf(nil "\tFLOC 11 %d" yCfg)
      "\tINFO cfg_info 52"
      "\tENDTEXT"
      "\tFIELD cancel_btn"
      sprintf(nil "\tFLOC 10 %d" yBtn)
      "\tMENUBUTTON \"Cancel\" 12 3"
      "\tENDFIELD"
      "\tFIELD save_btn"
      sprintf(nil "\tFLOC 25 %d" yBtn)
      "\tMENUBUTTON \"Save\" 12 3"
      "\tENDFIELD"
      "\tFIELD save_run_btn"
      sprintf(nil "\tFLOC 40 %d" yBtn)
      "\tMENUBUTTON \"Save && Run\" 14 3"
      "\tENDFIELD"
      "\tENDTILE"
      "\tENDFORM"
    ))

    buildString(lines "\n")
  )
)

procedure( _abcArtMainFormCB(fw)
  let( (fName defLw silkLw fmtInt fmtDec pfx oDir startDir picked
        normStem stemCheck dirCheck replaceAll selectedFilms sec errMsg effectivePrefix)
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
      (fw->curField == "sel_all_btn"
        foreach( fName fw->abcFilmFields
          axlFormSetField(fw fName t)
        )
      )
      (fw->curField == "sel_none_btn"
        foreach( fName fw->abcFilmFields
          axlFormSetField(fw fName nil)
        )
      )
      (fw->curField == "save_btn" || fw->curField == "save_run_btn"
        defLw  = _abcParseFloat(axlFormGetField(fw "def_lw"))
        silkLw = _abcParseFloat(axlFormGetField(fw "silk_lw"))
        fmtInt = _abcParseInt(axlFormGetField(fw "fmt_int"))
        fmtDec = _abcParseInt(axlFormGetField(fw "fmt_dec"))
        pfx    = _abcTrim(axlFormGetField(fw "prefix"))
        oDir   = _abcTrim(axlFormGetField(fw "output_dir"))
        replaceAll = if( axlFormGetField(fw "replace_all") then t else nil )

        stemCheck = if( pfx == "" then
          list(t nil)
        else
          normStem = _abcNormalizeBaseStem(pfx)
          _abcValidateStem(normStem ?allowDot t ?allowPercent nil)
        )
        dirCheck = _abcValidateOutputDir(oDir)

        selectedFilms = nil
        foreach( fName fw->abcFilmFields
          when( axlFormGetField(fw fName)
            sec = fw->abcFilmMap[fName]
            when( sec
              selectedFilms = cons(sec->name selectedFilms)
            )
          )
        )
        selectedFilms = reverse(selectedFilms)

        errMsg = cond(
          (null(fmtInt) || fmtInt < 0 || fmtInt > 5
            "Format integer places must be an integer between 0 and 5."
          )
          (null(fmtDec) || fmtDec < 0 || fmtDec > 6
            "Format decimal places must be an integer between 0 and 6."
          )
          (!car(stemCheck)
            cadr(stemCheck)
          )
          (!car(dirCheck)
            cadr(dirCheck)
          )
          (null(defLw) || defLw <= 0.0
            "Default undefined line width (mm) must be a positive number."
          )
          (null(silkLw) || silkLw <= 0.0
            "Silkscreen undefined line width (mm) must be a positive number."
          )
          (replaceAll && null(selectedFilms)
            "Select at least one film when 'Replace all existing films' is checked."
          )
          (t nil)
        )

        if( errMsg then
          axlUIConfirm(errMsg 'error)
        else
          effectivePrefix = cond(
            (pfx != "" pfx)
            (fw->abcInitialArtPrefix "")
            (t nil)
          )
          fw->abcUnits = if( axlFormGetField(fw "units_in") then 'inches else 'mm )
          fw->abcFmtInt = fmtInt
          fw->abcFmtDec = fmtDec
          fw->abcPrefix = effectivePrefix
          fw->abcRawPrefix = pfx
          fw->abcOutputDir = oDir
          fw->abcDefLw  = defLw
          fw->abcSilkLw = silkLw
          fw->abcReplaceAll = replaceAll
          fw->abcSelectedFilms = if( selectedFilms then selectedFilms else 'none )
          fw->abcAction = if( fw->curField == "save_btn" then 'save else 'save_run )
          axlFormClose(fw)
        )
      )
      (fw->curField == "cancel_btn" || fw->doneState != 0
        fw->abcAction = 'cancel
        axlFormClose(fw)
      )
    )
  )
)

procedure( _abcArtShowMainForm()
  let( (design brdDir cfgInfo cfgPath cfgSource sections formStr formSym fw filmMap filmFields
        idx sec fName defUnits savedUnitsStr savedFmtInt savedFmtDec savedDefLw savedSilkLw
        savedReplace savedFilmsStr savedFilmsList initArtPrefix initUiPfx defaultOutDir
        action unitsSym fmtInt fmtDec pfx rawPfx oDir relOut defLw silkLw replaceAll selFilms
        filmsStr runOk)
    design = axlDBGetDesign()
    if( !design then
      axlMsgPut("AB-Consult Artwork Error: no active design open.")
      axlUIConfirm("No active design open." 'error)
      _abcResetLastResult("artwork_setup")
      _abcRecordLastResult("artwork_setup" nil ?errors list("No active design open."))
      nil
    else
      cfgInfo = _abcArtResolveConfigPath(nil)
      if( !cfgInfo then
        axlUIConfirm("Could not locate artwork_films.cfg. Check command window for details." 'error)
        nil
      else
        cfgPath = car(cfgInfo)
        cfgSource = cadr(cfgInfo)
        sections = _abcArtParseConfig(cfgPath)
        if( !sections then
          axlUIConfirm("Failed to parse artwork_films.cfg. Check command window for details." 'error)
          nil
        else
          formStr = _abcArtBuildMainFormDefn(sections)
          formSym = gensym('_abcArtMainForm)
          set(formSym nil)
          fw = axlFormCreate(
            formSym
            list("abc_artwork_main" list(formStr))
            '("center" "block" "msglines" 0)
            '_abcArtMainFormCB
            t
            nil
          )
          if( !fw then
            nil
          else
            brdDir = _abcGetBrdDir()
            filmMap = makeTable("filmMap" nil)
            filmFields = nil
            idx = 0
            foreach( sec sections
              fName = sprintf(nil "film_%d" idx)
              filmMap[fName] = sec
              filmFields = cons(fName filmFields)
              idx++
            )
            filmFields = reverse(filmFields)

            initArtPrefix = _abcGetArtworkPrefix(design)
            initUiPfx = _abcGetUiInitialPrefix("artwork_setup" nil design)
            defaultOutDir = _abcResolveToolOutputDir(nil "artwork_setup" brdDir)

            defUnits = _abcArtDefaultUnits()
            when( _abcHasSetting("artwork_setup" "units")
              savedUnitsStr = lowerCase(_abcTrim(_abcGetSetting("artwork_setup" "units" "")))
              when( savedUnitsStr == "inches" defUnits = 'inches )
              when( savedUnitsStr == "mm" defUnits = 'mm )
            )
            savedFmtInt = _abcGetIntSetting("artwork_setup" "format_int" 3)
            when( savedFmtInt < 0 || savedFmtInt > 5 savedFmtInt = 3 )
            savedFmtDec = _abcGetIntSetting("artwork_setup" "format_dec" 5)
            when( savedFmtDec < 0 || savedFmtDec > 6 savedFmtDec = 5 )
            savedDefLw = _abcGetFloatSetting("artwork_setup" "default_lw" 0.1)
            when( !numberp(savedDefLw) || savedDefLw <= 0.0 savedDefLw = 0.1 )
            savedSilkLw = _abcGetFloatSetting("artwork_setup" "silk_lw" 0.15)
            when( !numberp(savedSilkLw) || savedSilkLw <= 0.0 savedSilkLw = 0.15 )
            savedReplace = _abcGetBoolSetting("artwork_setup" "replace_existing" t)
            savedFilmsList = nil
            when( _abcHasSetting("artwork_setup" "films")
              savedFilmsStr = _abcTrim(_abcGetSetting("artwork_setup" "films" ""))
              if( savedFilmsStr == "" || lowerCase(savedFilmsStr) == "none" then
                savedFilmsList = 'none
              else
                savedFilmsList = mapcar('_abcTrim parseString(savedFilmsStr ","))
              )
            )

            fw->abcFilmMap = filmMap
            fw->abcFilmFields = filmFields
            fw->abcInitialArtPrefix = initArtPrefix
            fw->abcAction = nil

            axlFormSetField(fw "units_mm" (defUnits == 'mm))
            axlFormSetField(fw "units_in" (defUnits == 'inches))
            axlFormSetField(fw "fmt_int" savedFmtInt)
            axlFormSetField(fw "fmt_dec" savedFmtDec)
            axlFormSetField(fw "prefix" initUiPfx)
            axlFormSetField(fw "output_dir" defaultOutDir)
            axlFormSetField(fw "def_lw" sprintf(nil "%.2f" float(savedDefLw)))
            axlFormSetField(fw "silk_lw" sprintf(nil "%.2f" float(savedSilkLw)))

            idx = 0
            foreach( sec sections
              fName = sprintf(nil "film_%d" idx)
              axlFormSetField(fw fName
                cond(
                  (savedFilmsList == 'none nil)
                  (savedFilmsList && listp(savedFilmsList) (if member(sec->name savedFilmsList) then t else nil))
                  (t sec->enabled)
                )
              )
              idx++
            )

            axlFormSetField(fw "replace_all" savedReplace)
            axlFormSetField(fw "cfg_info" sprintf(nil "%s (%s)" cfgPath cfgSource))

            axlFormDisplay(fw)
            axlUIWBlock(fw)

            action     = fw->abcAction
            unitsSym   = fw->abcUnits
            fmtInt     = fw->abcFmtInt
            fmtDec     = fw->abcFmtDec
            pfx        = fw->abcPrefix
            rawPfx     = fw->abcRawPrefix
            oDir       = fw->abcOutputDir
            defLw      = fw->abcDefLw
            silkLw     = fw->abcSilkLw
            replaceAll = fw->abcReplaceAll
            selFilms   = fw->abcSelectedFilms
            set(formSym nil)

            cond(
              (action == 'save || action == 'save_run
                relOut = _abcToRelativeOutputDir(oDir brdDir)
                filmsStr = cond(
                  (selFilms == 'none "none")
                  (selFilms && listp(selFilms) buildString(selFilms ","))
                  (t "")
                )
                _abcSetSectionSettings("artwork_setup" list(
                  list("prefix" (if stringp(rawPfx) then rawPfx else ""))
                  list("output_dir" relOut)
                  list("units" (if unitsSym == 'inches then "inches" else "mm"))
                  list("format_int" fmtInt)
                  list("format_dec" fmtDec)
                  list("default_lw" defLw)
                  list("silk_lw" silkLw)
                  list("replace_existing" replaceAll)
                  list("films" filmsStr)
                ))
                if( action == 'save then
                  axlMsgPut("AB-Consult Artwork Setup: settings saved to ABC_SETTINGS (remember to save .brd).")
                  t
                else
                  runOk = abcArtworkRun(
                    ?defaultLineWidth defLw
                    ?silkLineWidth silkLw
                    ?units unitsSym
                    ?formatInt fmtInt
                    ?formatDec fmtDec
                    ?prefix pfx
                    ?replaceExisting replaceAll
                    ?films selFilms
                    ?configFile cfgPath
                    ?outputDir oDir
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
  )
)

procedure( abcArtworkCmd(@rest args)
  let( (parsed)
    parsed = _abcParseCliArgs(args)
    cond(
      (!parsed->ok
        _abcResetLastResult("artwork_setup")
        _abcRecordLastResult("artwork_setup" nil ?errors list(parsed->errMsg))
        axlMsgPut("AB-Consult Artwork Setup Error: %s" parsed->errMsg)
        nil
      )
      (parsed->interactive
        _abcArtShowMainForm()
      )
      (t
        abcArtworkRun(
          ?outputDir parsed->outputDir
          ?prefix parsed->prefix
          ?interactive nil
        )
      )
    )
  )
)

axlCmdRegister("abc_artwork_setup" 'abcArtworkCmd ?cmdType "interactive")
