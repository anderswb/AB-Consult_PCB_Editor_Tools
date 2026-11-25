;=============================================================================
; AB-Consult - Pre-Flight Check Tool (Cadence PCB Editor 23.1)
; Strict read-only 6-check release verification:
;   1. Database integrity (dbdoctor -check_only -no_dyn_shape_update; no Xnet regen)
;   2. Dynamic & degassing shapes up to date (0 out of date)
;   3. Zero unplaced components
;   4. Zero unrouted nets / connections
;   5. DRCs up to date (drcState == t) and 0 unwaived DRCs (waived allowed)
;   6. Board outline present (BOARD GEOMETRY/DESIGN_OUTLINE or OUTLINE)
;=============================================================================

procedure( _abcPreflightFormatPreview(items maxShow)
  let( (shown restCnt)
    if( length(items) <= maxShow then
      buildString(items ", ")
    else
      shown = nil
      for( i 1 maxShow
        shown = cons(nth((i - 1) items) shown)
      )
      restCnt = length(items) - maxShow
      sprintf(nil "%s, ... (+%d more)" buildString(reverse(shown) ", ") restCnt)
    )
  )
)

procedure( _abcPreflightParseDbdoctorLog(logPath)
  let( (p line low errCnt warnCnt parsedErr)
    errCnt = 0
    warnCnt = 0
    when( stringp(logPath) && isFile(logPath)
      p = infile(logPath)
      when( p
        unwindProtect(
          while( gets(line p)
            low = lowerCase(_abcTrim(line))
            cond(
              (pcreMatchp("([0-9]+)\\s+error" low)
                parsedErr = _abcParseInt(pcreSubstitute("\\1"))
                when( fixp(parsedErr) && parsedErr > errCnt
                  errCnt = parsedErr
                )
              )
              (pcreMatchp("^error\\b" low) || pcreMatchp("^e-" low)
                errCnt++
              )
              (pcreMatchp("([0-9]+)\\s+warning" low)
                parsedErr = _abcParseInt(pcreSubstitute("\\1"))
                when( fixp(parsedErr) && parsedErr > warnCnt
                  warnCnt = parsedErr
                )
              )
            )
          )
          close(p)
        )
      )
    )
    list(nil 'errors errCnt 'warnings warnCnt)
  )
)

procedure( _abcPreflightRunDbCheck(brdDir)
  let( (tempBase tmpDir batchRes logPath parsed errCnt ok)
    tempBase = _abcTrim(getShellEnvVar("TEMP"))
    when( tempBase == ""
      tempBase = _abcTrim(getShellEnvVar("TMP"))
    )
    when( tempBase == "" && isCallable('axlTempDirectory)
      tempBase = _abcTrim(axlTempDirectory())
    )
    when( tempBase == ""
      tempBase = brdDir
    )
    tempBase = _abcStripTrailingSlash(tempBase)
    _abcTmpSeq++
    tmpDir = _abcJoinPath(tempBase sprintf(nil "abc_dbchk_%s_%d" symbolToString(gensym('d)) _abcTmpSeq))
    while( isDir(tmpDir)
      _abcTmpSeq++
      tmpDir = _abcJoinPath(tempBase sprintf(nil "abc_dbchk_%s_%d" symbolToString(gensym('d)) _abcTmpSeq))
    )
    batchRes = nil
    errCnt = 0
    ok = nil
    if( !_abcEnsureDir(tmpDir) then
      list(nil 'ok nil 'batchStatus nil 'errorCount 1 'msg sprintf(nil "Could not create temp dir %s for dbdoctor." tmpDir))
    else
      unwindProtect(
        progn(
          batchRes = _abcRunInOutputDir(brdDir tmpDir
            lambda( ()
              axlRunBatchDBProgram(
                "dbdoctor"
                "dbdoctor -check_only -no_dyn_shape_update %s"
                ?noUnload nil
                ?reloadDB nil
                ?silent t
                ?noLogview t
                ?warnProgram t
              )
            )
          )
          logPath = _abcJoinPath(tmpDir "dbdoctor.log")
          unless( isFile(logPath)
            logPath = _abcResolveLogPath(brdDir "dbdoctor.log" tmpDir)
          )
          parsed = _abcPreflightParseDbdoctorLog(logPath)
          errCnt = parsed->errors
          ok = (batchRes == t || (fixp(batchRes) && batchRes <= 1)) && (errCnt == 0)
        )
        _abcRemoveDirRecursive(tmpDir)
      )
      list(nil
        'ok ok
        'batchStatus batchRes
        'errorCount errCnt
        'msg (if ok then nil else sprintf(nil "dbdoctor -check_only reported %d error(s) (exit=%L)." errCnt batchRes))
      )
    )
  )
)

procedure( _abcPreflightCheckOutline()
  let( (hasOutline)
    hasOutline = nil
    _abcWithSavedState(
      lambda( ()
        let( (lay sel)
          foreach( lay '("BOARD GEOMETRY/DESIGN_OUTLINE" "BOARD GEOMETRY/OUTLINE")
            when( !hasOutline && axlIsLayer(lay)
              axlClearSelSet()
              axlVisibleDesign(nil)
              axlVisibleLayer(lay t)
              axlSetFindFilter(
                ?enabled '("NOALL" "SHAPES" "LINES")
                ?onButtons '("NOALL" "SHAPES" "LINES")
              )
              axlAddSelectAll()
              sel = axlGetSelSet()
              when( sel && length(sel) > 0
                hasOutline = t
              )
              axlClearSelSet()
            )
          )
        )
      )
    )
    hasOutline
  )
)

procedure( abcPreflightRun(@key (interactive nil))
  let( (design brdDir dbRes dbOk oodShapes oodDegas shapesOk
        comp unplacedList compName unplacedOk
        net rats unroutedCount unroutedNets unroutedOk
        drcState drcCount waivedCount drcOk
        outlineOk failReasons allOk msg details)
    _abcResetLastResult("preflight")
    axlDBRefreshId(nil)
    design = axlDBGetDesign()
    if( !design then
      axlMsgPut("AB-Consult Error: no active design open.")
      when( interactive
        axlUIConfirm("No active design open." 'error)
      )
      _abcRecordLastResult("preflight" nil ?errors '("No active design open."))
    else
      brdDir = _abcGetBrdDir()
      axlMsgPut("AB-Consult Pre-Flight Check: starting read-only verification...")

      ; 1. Database integrity (dbdoctor -check_only -no_dyn_shape_update; no Xnet regen)
      dbRes = _abcPreflightRunDbCheck(brdDir)
      dbOk = dbRes->ok

      ; 2. Dynamic & degassing shapes up to date
      oodShapes = axlDBDynamicShapes(nil)
      unless( fixp(oodShapes)
        oodShapes = 0
      )
      oodDegas = if( isCallable('axlShapeGetDegasOutOfDateCount) then
        axlShapeGetDegasOutOfDateCount()
      else
        0
      )
      unless( fixp(oodDegas)
        oodDegas = 0
      )
      shapesOk = (oodShapes == 0 && oodDegas == 0)

      ; 3. Zero unplaced components
      unplacedList = nil
      foreach( comp design->components
        when( comp && null(comp->symbol)
          compName = _abcTrim(comp->name)
          when( compName == ""
            compName = "<unnamed>"
          )
          unplacedList = cons(compName unplacedList)
        )
      )
      unplacedList = _abcSortNat(reverse(unplacedList))
      unplacedOk = null(unplacedList)

      ; 4. Zero unrouted nets / connections
      unroutedCount = 0
      unroutedNets = nil
      foreach( net design->nets
        when( net && net->objType == "net"
          rats = net->ratsnest
          when( rats
            let( (netUnrouted rat)
              netUnrouted = 0
              foreach( rat rats
                when( rat && null(rat->pinsConnected)
                  netUnrouted++
                )
              )
              when( netUnrouted > 0
                unroutedCount = unroutedCount + netUnrouted
                when( stringp(net->name) && _abcTrim(net->name) != ""
                  unroutedNets = cons(_abcTrim(net->name) unroutedNets)
                )
              )
            )
          )
        )
      )
      unroutedNets = _abcSortNat(reverse(unroutedNets))
      unroutedOk = (unroutedCount == 0)

      ; 5. DRCs up to date & zero unwaived DRCs
      drcState = design->drcState
      drcCount = axlDRCGetCount()
      unless( fixp(drcCount)
        drcCount = 0
      )
      waivedCount = if( isCallable('axlDRCWaiveGetCount) then
        axlDRCWaiveGetCount()
      else
        0
      )
      unless( fixp(waivedCount)
        waivedCount = 0
      )
      drcOk = (drcState == t && drcCount == 0)

      ; 6. Board outline present
      outlineOk = _abcPreflightCheckOutline()

      ; Build failure list & console checklist
      failReasons = nil
      if( dbOk then
        axlMsgPut("  [PASS] Database check (dbdoctor -check_only: 0 errors)")
      else
        axlMsgPut("  [FAIL] Database check: %s" dbRes->msg)
        failReasons = cons(sprintf(nil "- Database check failed: %s" dbRes->msg) failReasons)
      )

      if( shapesOk then
        axlMsgPut("  [PASS] Shapes up to date (dynamic=0, degas=0)")
      else
        axlMsgPut("  [FAIL] Shapes out of date (dynamic=%d, degas=%d)" oodShapes oodDegas)
        when( oodShapes > 0
          failReasons = cons(sprintf(nil "- Dynamic shapes out of date: %d (update shapes manually)" oodShapes) failReasons)
        )
        when( oodDegas > 0
          failReasons = cons(sprintf(nil "- Degassing shapes out of date: %d (update degas shapes manually)" oodDegas) failReasons)
        )
      )

      if( unplacedOk then
        axlMsgPut("  [PASS] All components placed (0 unplaced)")
      else
        axlMsgPut("  [FAIL] Unplaced components (%d): %s" length(unplacedList) _abcPreflightFormatPreview(unplacedList 8))
        failReasons = cons(sprintf(nil "- Unplaced components: %d (%s)" length(unplacedList) _abcPreflightFormatPreview(unplacedList 8)) failReasons)
      )

      if( unroutedOk then
        axlMsgPut("  [PASS] All nets routed (0 unrouted connections)")
      else
        axlMsgPut("  [FAIL] Unrouted connections: %d across %d net(s) (%s)"
          unroutedCount length(unroutedNets) _abcPreflightFormatPreview(unroutedNets 8))
        failReasons = cons(sprintf(nil "- Unrouted connections: %d (%s)" unroutedCount _abcPreflightFormatPreview(unroutedNets 8)) failReasons)
      )

      if( drcOk then
        if( waivedCount > 0 then
          axlMsgPut("  [PASS] DRCs up to date (0 unwaived, %d waived)" waivedCount)
        else
          axlMsgPut("  [PASS] DRCs up to date (0 unwaived, 0 waived)")
        )
      else
        axlMsgPut("  [FAIL] DRCs (drcState=%L, unwaived=%d, waived=%d)" drcState drcCount waivedCount)
        when( drcState != t
          failReasons = cons(sprintf(nil "- DRCs out of date (drcState=%L; run Update DRC manually)" drcState) failReasons)
        )
        when( drcCount > 0
          failReasons = cons(sprintf(nil "- Unwaived DRC errors: %d" drcCount) failReasons)
        )
      )

      if( outlineOk then
        axlMsgPut("  [PASS] Board outline present (DESIGN_OUTLINE / OUTLINE)")
      else
        axlMsgPut("  [FAIL] Board outline missing (no geometry on BOARD GEOMETRY/DESIGN_OUTLINE or OUTLINE)")
        failReasons = cons("- Board outline missing (no geometry on BOARD GEOMETRY/DESIGN_OUTLINE or OUTLINE)" failReasons)
      )

      failReasons = reverse(failReasons)
      allOk = (dbOk && shapesOk && unplacedOk && unroutedOk && drcOk && outlineOk)

      details = list(nil
        'dbCheckOk dbOk
        'dbCheckStatus dbRes->batchStatus
        'dbCheckErrors dbRes->errorCount
        'oodDynamicShapes oodShapes
        'oodDegasShapes oodDegas
        'unplacedCount length(unplacedList)
        'unplacedRefdes unplacedList
        'unroutedCount unroutedCount
        'unroutedNets unroutedNets
        'drcState drcState
        'drcCount drcCount
        'waivedCount waivedCount
        'outlinePresent outlineOk
      )

      if( allOk then
        axlMsgPut("AB-Consult Pre-Flight Check: PASSED (all 6 checks passed).")
        when( interactive
          msg = if( waivedCount > 0 then
            sprintf(nil "Pre-Flight Check PASSED (all 6 checks).\n\nNote: %d waived DRC(s) present." waivedCount)
          else
            "Pre-Flight Check PASSED (all 6 checks)."
          )
          axlUIConfirm(msg)
        )
        _abcRecordLastResult("preflight" t ?details details)
      else
        axlMsgPut("AB-Consult Pre-Flight Check: FAILED (%d issue(s))." length(failReasons))
        when( interactive
          axlUIConfirm(
            sprintf(nil "Pre-Flight Check FAILED:\n\n%s" buildString(failReasons "\n"))
            'error
          )
        )
        _abcRecordLastResult("preflight" nil ?errors failReasons ?details details)
      )
    )
  )
)

procedure( abcPreflightCmd(@rest args)
  let( (modeArg errMsg)
    cond(
      (null(args)
        abcPreflightRun(?interactive t)
      )
      (length(args) == 1 && _abcIsBatchModeArg(car(args))
        abcPreflightRun(?interactive nil)
      )
      (t
        modeArg = car(args)
        errMsg = sprintf(nil "Invalid arguments %L (use no args for interactive check, or 'batch')." args)
        axlMsgPut("AB-Consult Error: %s" errMsg)
        _abcRecordLastResult("preflight" nil ?errors list(errMsg))
      )
    )
  )
)

axlCmdRegister("abc_preflight" 'abcPreflightCmd ?cmdType "general")
