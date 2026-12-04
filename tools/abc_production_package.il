;=============================================================================
; AB-Consult - Production Package Generator (Cadence PCB Editor 23.1)
; Unified orchestrator calling standalone AB-Consult tools in dependency order,
; routing outputs into a structured release directory and honoring in-.brd
; ABC_SETTINGS. Never auto-saves .brd.
;=============================================================================

;-----------------------------------------------------------------------------
; Inline Form Definition (finline.il rules)
; Rules (Cadence SPB 23.1 finline.il):
;   - Every non-blank line must contain a tab character
;   - Escape double quotes with \"
;   - Escape or avoid parentheses ()
;-----------------------------------------------------------------------------

_abcProdPkgMainFormDefn = '("
	FILE_TYPE=FORM_DEFN VERSION=2
	FORM
	FIXED
	PORT 66 43
	HEADER \"AB-Consult - Production Package Generator\"

	TILE

	GROUP \"Release Settings\"
	FLOC 2 1
	FSIZE 62 12
	ENDGROUP

	TEXT \"PCB SN:\"
	FLOC 4 3
	ENDTEXT

	FIELD pcb_sn
	FLOC 20 3
	STRFILLIN 40 128
	ENDFIELD

	TEXT \"PCBA SN:\"
	FLOC 4 5
	ENDTEXT

	FIELD pcba_sn
	FLOC 20 5
	STRFILLIN 40 128
	ENDFIELD

	TEXT \"Output Directory:\"
	FLOC 4 8
	ENDTEXT

	FIELD output_dir
	FLOC 20 8
	STRFILLIN 29 512
	ENDFIELD

	FIELD browse_btn
	FLOC 52 8
	MENUBUTTON \"Browse...\" 10 3
	ENDFIELD

	FIELD stop_on_error
	FLOC 4 10
	CHECKLIST \"Stop on error\"
	ENDFIELD

	GROUP \"Pipeline Steps\"
	FLOC 2 14
	FSIZE 62 23
	ENDGROUP

	FIELD sel_all_btn
	FLOC 4 16
	MENUBUTTON \"Select All\" 12 3
	ENDFIELD

	FIELD sel_none_btn
	FLOC 18 16
	MENUBUTTON \"Unselect All\" 14 3
	ENDFIELD

	FIELD step_preflight
	FLOC 4 19
	CHECKLIST \"1. Pre-Flight Check\"
	ENDFIELD

	FIELD step_nc_legend
	FLOC 4 21
	CHECKLIST \"2. Prepare Drill / Route Legend\"
	ENDFIELD

	FIELD step_impedance
	FLOC 4 23
	CHECKLIST \"3. Prepare Impedance Control Layers\"
	ENDFIELD

	FIELD step_artwork_setup
	FLOC 4 25
	CHECKLIST \"4. Prepare Artwork Setup\"
	ENDFIELD

	FIELD step_artwork_gen
	FLOC 4 27
	CHECKLIST \"5. Generate Artwork - Gerbers\"
	ENDFIELD

	FIELD step_nc_gen
	FLOC 4 29
	CHECKLIST \"6. Generate Drill / Route\"
	ENDFIELD

	FIELD step_ipc356
	FLOC 4 31
	CHECKLIST \"7. Generate IPC-D-356A Netlist\"
	ENDFIELD

	FIELD step_pnp
	FLOC 4 33
	CHECKLIST \"8. Generate Pick n Place\"
	ENDFIELD

	FIELD step_assembly_pdf
	FLOC 4 35
	CHECKLIST \"9. Generate Assembly Drawing PDF\"
	ENDFIELD

	FIELD cancel_btn
	FLOC 12 38
	MENUBUTTON \"Cancel\" 12 3
	ENDFIELD

	FIELD save_btn
	FLOC 27 38
	MENUBUTTON \"Save\" 12 3
	ENDFIELD

	FIELD save_run_btn
	FLOC 42 38
	MENUBUTTON \"Save && Run\" 14 3
	ENDFIELD

	ENDTILE
	ENDFORM
")

_abcProdPkgStepFields = list(
  "step_preflight"
  "step_nc_legend"
  "step_impedance"
  "step_artwork_setup"
  "step_artwork_gen"
  "step_nc_gen"
  "step_ipc356"
  "step_pnp"
  "step_assembly_pdf"
)

;-----------------------------------------------------------------------------
; Helpers for Loading Saved Per-Tool Options
;-----------------------------------------------------------------------------

procedure( _abcProdPkgInvokeArtworkSetup(pcbSn gerberDir)
  let( (unitsVal unitsStr fmtInt fmtDec defLw silkLw replaceAll filmsVal filmsStr artPfx)
    unitsVal = nil
    when( _abcHasSetting("artwork_setup" "units")
      unitsStr = lowerCase(_abcTrim(_abcGetSetting("artwork_setup" "units" "")))
      when( unitsStr == "inches" unitsVal = 'inches )
      when( unitsStr == "mm" unitsVal = 'mm )
    )
    fmtInt = _abcGetIntSetting("artwork_setup" "format_int" 3)
    when( fmtInt < 0 || fmtInt > 5 fmtInt = 3 )
    fmtDec = _abcGetIntSetting("artwork_setup" "format_dec" 5)
    when( fmtDec < 0 || fmtDec > 6 fmtDec = 5 )
    defLw = _abcGetFloatSetting("artwork_setup" "default_lw" 0.1)
    when( !numberp(defLw) || defLw <= 0.0 defLw = 0.1 )
    silkLw = _abcGetFloatSetting("artwork_setup" "silk_lw" 0.15)
    when( !numberp(silkLw) || silkLw <= 0.0 silkLw = 0.15 )
    replaceAll = _abcGetBoolSetting("artwork_setup" "replace_existing" t)
    filmsVal = nil
    when( _abcHasSetting("artwork_setup" "films")
      filmsStr = _abcTrim(_abcGetSetting("artwork_setup" "films" ""))
      if( filmsStr == "" || lowerCase(filmsStr) == "none" then
        filmsVal = 'none
      else
        filmsVal = mapcar('_abcTrim parseString(filmsStr ","))
      )
    )
    ; axlDBAddProp rejects '%' in ARTWORK_PREFIX; pass nil when '%' is present
    artPfx = if( stringp(pcbSn) && nindex(pcbSn "%") then nil else pcbSn )
    abcArtworkRun(
      ?defaultLineWidth defLw
      ?silkLineWidth silkLw
      ?units unitsVal
      ?formatInt fmtInt
      ?formatDec fmtDec
      ?prefix artPfx
      ?replaceExisting replaceAll
      ?films filmsVal
      ?outputDir gerberDir
      ?interactive nil
    )
  )
)

procedure( _abcProdPkgInvokeNcGen(pcbSn drillDir)
  let( (fmtInt fmtDec runDrill runRoute)
    fmtInt = _abcGetIntSetting("nc_gen" "format_int" 3)
    when( fmtInt < 1 || fmtInt > 9 fmtInt = 3 )
    fmtDec = _abcGetIntSetting("nc_gen" "format_dec" 5)
    when( fmtDec < 1 || fmtDec > 9 fmtDec = 5 )
    runDrill = _abcGetBoolSetting("nc_gen" "run_drill" t)
    runRoute = _abcGetBoolSetting("nc_gen" "run_route" t)
    unless( runDrill || runRoute
      runDrill = t
      runRoute = t
    )
    abcNcGenRun(
      ?formatInt fmtInt
      ?formatDec fmtDec
      ?prefix pcbSn
      ?outputDir drillDir
      ?runDrill runDrill
      ?runRoute runRoute
      ?feedrate 1
      ?interactive nil
    )
  )
)

procedure( _abcProdPkgInvokeIpc356(pcbSn netlistDir)
  let( (fmt ignBack ignWire expEmb)
    fmt = _abcTrim(_abcGetSetting("ipc356" "format" "356A"))
    when( fmt == "" fmt = "356A" )
    ignBack = _abcGetBoolSetting("ipc356" "ignore_backdrill" nil)
    ignWire = _abcGetBoolSetting("ipc356" "ignore_wirebond" nil)
    expEmb  = _abcGetBoolSetting("ipc356" "export_embedded" nil)
    abcIpc356Run(
      ?prefix pcbSn
      ?outputDir netlistDir
      ?format fmt
      ?ignoreBackdrill ignBack
      ?ignoreWirebond ignWire
      ?exportEmbedded expEmb
      ?interactive nil
    )
  )
)

procedure( _abcProdPkgInvokePnp(pcbaSn pnpDir interactive)
  let( (origStr origMode)
    origStr = lowerCase(_abcTrim(_abcGetSetting("pnp" "origin_mode" "symbol")))
    origMode = if( origStr == "bodycenter" then 'bodyCenter else 'symbol )
    abcPnpRun(
      ?prefix pcbaSn
      ?outputDir pnpDir
      ?originMode origMode
      ?interactive interactive
    )
  )
)

procedure( _abcProdPkgInvokeAssemblyPdf(pcbaSn rootDir)
  let( (incTop incBot pSize orient sMode sFac outWidth)
    incTop = _abcGetBoolSetting("assembly_pdf" "include_top" t)
    incBot = _abcGetBoolSetting("assembly_pdf" "include_bot" t)
    unless( incTop || incBot
      incTop = t
      incBot = t
    )
    pSize = _abcTrim(_abcGetSetting("assembly_pdf" "paper_size" "A3"))
    when( pSize == "" pSize = "A3" )
    orient = _abcTrim(_abcGetSetting("assembly_pdf" "orientation" "landscape"))
    when( orient == "" orient = "landscape" )
    sMode = _abcTrim(_abcGetSetting("assembly_pdf" "scale_mode" "scale"))
    when( sMode == "" sMode = "scale" )
    sFac = _abcGetFloatSetting("assembly_pdf" "scale_factor" 1.0)
    when( !numberp(sFac) || sFac <= 0.0 sFac = 1.0 )
    outWidth = _abcGetFloatSetting("assembly_pdf" "outline_width_mm" 0.1)
    when( !numberp(outWidth) || outWidth < 0.0 outWidth = 0.1 )
    abcAssemblyPdfRun(
      ?prefix pcbaSn
      ?outputDir rootDir
      ?includeTop incTop
      ?includeBot incBot
      ?paperSize pSize
      ?orientation orient
      ?scaleMode sMode
      ?scaleFactor sFac
      ?outlineWidthMm outWidth
      ?openAfter nil
      ?interactive nil
    )
  )
)

procedure( _abcProdPkgCleanupDirNoise(dirPath cleanLogs)
  let( (norm entries fn fullPath low removed)
    norm = _abcStripTrailingSlash(dirPath)
    removed = 0
    when( norm != "" && isDir(norm)
      entries = getDirFiles(norm)
      foreach( fn entries
        when( stringp(fn) && fn != "." && fn != ".."
          fullPath = _abcJoinPath(norm fn)
          low = lowerCase(fn)
          cond(
            (isDir(fullPath) && low == "signoise.run"
              _abcRemoveDirRecursive(fullPath)
              removed++
            )
            (isFile(fullPath) && pcreMatchp(",[0-9]+$" fn)
              _abcRemoveFileSafe(fullPath)
              removed++
            )
            (isFile(fullPath) && pcreMatchp("^__abc_" low)
              _abcRemoveFileSafe(fullPath)
              removed++
            )
            (cleanLogs && isFile(fullPath) &&
             member(low '("photoplot.log" "ncdrill.log" "ncroute.log" "ipc356_out.log" "pdf_out.log"))
              _abcRemoveFileSafe(fullPath)
              removed++
            )
          )
        )
      )
    )
    removed
  )
)

procedure( _abcProdPkgCleanupAllNoise(outDir overallOk)
  let( (dirs d total)
    dirs = list(
      outDir
      _abcJoinPath(outDir "gerbers")
      _abcJoinPath(_abcJoinPath(outDir "gerbers") "z-ctrl")
      _abcJoinPath(outDir "drill")
      _abcJoinPath(outDir "netlist")
      _abcJoinPath(outDir "pnp")
    )
    total = 0
    foreach( d dirs
      total = total + _abcProdPkgCleanupDirNoise(d overallOk)
    )
    total
  )
)

;-----------------------------------------------------------------------------
; Core Production Package Runner (Decoupled Headless + Interactive API)
;-----------------------------------------------------------------------------

procedure( abcProductionPackageRun(
  @key (outputDir nil)
       (pcbSn nil)
       (pcbaSn nil)
       (stopOnError t)
       (runPreflight t)
       (runNcLegend t)
       (runImpedance t)
       (runArtworkSetup t)
       (runArtworkGen t)
       (runNcGen t)
       (runIpc356 t)
       (runPnp t)
       (runAssemblyPdf t)
       (interactive nil)
)
  let( (design dirCheck brdDir outDir effPcbSn effPcbaSn artPfx normPfx
        pcbCheck pcbaCheck gerberDir drillDir netlistDir pnpDir
        stepDefs anyEnabled halted stepSpec stepKey stepLabel stepEnabled stepFn
        stepOk stepRes stepStatus stepFiles stepWarns stepErrs
        stepSummaries allFiles allWarnings allErrors overallOk summaryLines msg errMsg)

    _abcResetLastResult("production_package")
    allFiles = nil
    allWarnings = nil
    allErrors = nil
    stepSummaries = nil
    design = axlDBGetDesign()
    dirCheck = _abcValidateOutputDir(outputDir)

    cond(
      (!design
        errMsg = "AB-Consult Production Package Error: no active design open."
        axlMsgPut("%s" errMsg)
        when( interactive
          axlUIConfirm("No active design open." 'error)
        )
        _abcRecordLastResult("production_package" nil ?errors list(errMsg))
      )
      (!car(dirCheck)
        errMsg = sprintf(nil "AB-Consult Production Package Error: %s" cadr(dirCheck))
        axlMsgPut("%s" errMsg)
        when( interactive
          axlUIConfirm(cadr(dirCheck) 'error)
        )
        _abcRecordLastResult("production_package" nil ?errors list(errMsg))
      )
      (t
        brdDir = _abcGetBrdDir()
        outDir = _abcResolveToolOutputDir(outputDir "package" brdDir)

        effPcbSn = cond(
          (stringp(pcbSn) _abcTrim(pcbSn))
          (_abcHasSetting("package" "pcb_sn") _abcTrim(_abcGetSetting("package" "pcb_sn" "")))
          (t
            artPfx = _abcGetArtworkPrefix(design)
            if( artPfx then
              normPfx = _abcNormalizeBaseStem(artPfx)
              if( normPfx then normPfx else "" )
            else
              ""
            )
          )
        )
        effPcbaSn = cond(
          (stringp(pcbaSn) _abcTrim(pcbaSn))
          (_abcHasSetting("package" "pcba_sn") _abcTrim(_abcGetSetting("package" "pcba_sn" "")))
          (t "")
        )

        pcbCheck = if( effPcbSn == "" then
          list(t nil)
        else
          _abcValidateStem(_abcNormalizeBaseStem(effPcbSn) ?allowDot t ?allowPercent t)
        )
        pcbaCheck = if( effPcbaSn == "" then
          list(t nil)
        else
          _abcValidateStem(_abcNormalizeBaseStem(effPcbaSn) ?allowDot t ?allowPercent t)
        )

        anyEnabled = (runPreflight || runNcLegend || runImpedance || runArtworkSetup ||
                      runArtworkGen || runNcGen || runIpc356 || runPnp || runAssemblyPdf)

        errMsg = cond(
          (!car(pcbCheck) sprintf(nil "Invalid PCB SN: %s" cadr(pcbCheck)))
          (!car(pcbaCheck) sprintf(nil "Invalid PCBA SN: %s" cadr(pcbaCheck)))
          (!anyEnabled "No pipeline steps selected.")
          (t nil)
        )

        if( errMsg then
          axlMsgPut("AB-Consult Production Package Error: %s" errMsg)
          when( interactive
            axlUIConfirm(errMsg 'error)
          )
          _abcRecordLastResult("production_package" nil ?outputDir outDir ?stem effPcbSn ?errors list(errMsg))
        else
          gerberDir  = _abcJoinPath(outDir "gerbers")
          drillDir   = _abcJoinPath(outDir "drill")
          netlistDir = _abcJoinPath(outDir "netlist")
          pnpDir     = _abcJoinPath(outDir "pnp")

          stepDefs = list(
            list("preflight"         "Pre-Flight Check"           runPreflight    lambda(() abcPreflightRun(?interactive nil)))
            list("nc_legend"         "Drill / Route Legend"       runNcLegend     lambda(() abcNcLegendRun(?interactive nil)))
            list("impedance_control" "Impedance Control Layers"   runImpedance    lambda(() abcImpedanceControlRun()))
            list("artwork_setup"     "Artwork Setup"              runArtworkSetup lambda(() _abcProdPkgInvokeArtworkSetup(effPcbSn gerberDir)))
            list("artwork_gen"       "Artwork Generator (Gerber)" runArtworkGen   lambda(() abcArtworkGenRun(?prefix effPcbSn ?outputDir gerberDir ?zctrlSubdir "z-ctrl" ?interactive nil)))
            list("nc_gen"            "Drill / Route Generator"    runNcGen        lambda(() _abcProdPkgInvokeNcGen(effPcbSn drillDir)))
            list("ipc356"            "IPC-D-356A Netlist"         runIpc356       lambda(() _abcProdPkgInvokeIpc356(effPcbSn netlistDir)))
            list("pnp"               "Pick n Place"               runPnp          lambda(() _abcProdPkgInvokePnp(effPcbaSn pnpDir interactive)))
            list("assembly_pdf"      "Assembly Drawing PDF"       runAssemblyPdf  lambda(() _abcProdPkgInvokeAssemblyPdf(effPcbaSn outDir)))
          )

          axlMsgPut("AB-Consult Production Package: starting run...")
          axlMsgPut("  Output directory: %s" outDir)
          axlMsgPut("  PCB SN: %s | PCBA SN: %s | Stop on error: %s"
            if( effPcbSn != "" then effPcbSn else "(none)" )
            if( effPcbaSn != "" then effPcbaSn else "(none)" )
            if( stopOnError then "ON" else "OFF" ))

          halted = nil
          overallOk = t

          foreach( stepSpec stepDefs
            stepKey     = nth(0 stepSpec)
            stepLabel   = nth(1 stepSpec)
            stepEnabled = nth(2 stepSpec)
            stepFn      = nth(3 stepSpec)

            when( stepEnabled
              if( halted then
                stepSummaries = cons(list(nil 'tool stepKey 'label stepLabel 'status "skipped" 'ok nil 'fileCount 0 'warnings nil 'errors nil) stepSummaries)
              else
                stepOk = funcall(stepFn)
                stepRes = abcGetLastResult(stepKey)
                stepStatus = cond(
                  (stepRes && stringp(stepRes->status) stepRes->status)
                  (stepOk "ok")
                  (t "error")
                )
                stepFiles = if( stepRes && listp(stepRes->generatedFiles) then stepRes->generatedFiles else nil )
                stepWarns = if( stepRes && listp(stepRes->warnings) then stepRes->warnings else nil )
                stepErrs  = if( stepRes && listp(stepRes->errors) then stepRes->errors else nil )

                foreach( f stepFiles
                  allFiles = cons(f allFiles)
                )
                foreach( w stepWarns
                  allWarnings = cons(sprintf(nil "[%s] %s" stepLabel w) allWarnings)
                )
                foreach( e stepErrs
                  allErrors = cons(sprintf(nil "[%s] %s" stepLabel e) allErrors)
                )
                unless( stepOk
                  overallOk = nil
                  when( null(stepErrs)
                    allErrors = cons(sprintf(nil "[%s] Step failed." stepLabel) allErrors)
                  )
                  when( stopOnError
                    halted = t
                  )
                )
                stepSummaries = cons(list(nil
                  'tool stepKey
                  'label stepLabel
                  'status stepStatus
                  'ok (if stepOk then t else nil)
                  'fileCount length(stepFiles)
                  'warnings stepWarns
                  'errors stepErrs
                ) stepSummaries)
              )
            )
          )

          stepSummaries = reverse(stepSummaries)
          allFiles = reverse(allFiles)
          allWarnings = reverse(allWarnings)
          allErrors = reverse(allErrors)

          ; Targeted post-run cleanup of backups (*,1), signoise.run/, and temp/log clutter
          let( (cleanedCount)
            cleanedCount = _abcProdPkgCleanupAllNoise(outDir overallOk)
            when( cleanedCount > 0
              axlMsgPut("AB-Consult Production Package: cleaned %d backup/temp item(s) from output folders." cleanedCount)
            )
          )

          ; Consolidated summary report
          summaryLines = nil
          axlMsgPut("AB-Consult Production Package Summary:")
          foreach( s stepSummaries
            let( (tag line)
              tag = cond(
                (s->status == "ok" "PASS")
                (s->status == "warn" "WARN")
                (s->status == "skipped" "SKIP")
                (t "FAIL")
              )
              line = if( s->fileCount > 0 then
                sprintf(nil "[%s] %s (%d file(s))" tag s->label s->fileCount)
              else
                sprintf(nil "[%s] %s" tag s->label)
              )
              axlMsgPut("  %s" line)
              summaryLines = cons(line summaryLines)
            )
          )
          summaryLines = reverse(summaryLines)

          if( overallOk then
            axlMsgPut("AB-Consult Production Package: COMPLETE (%d file(s) generated)." length(allFiles))
          else
            axlMsgPut("AB-Consult Production Package: FAILED (%d error(s), %d file(s) generated)."
              length(allErrors) length(allFiles))
          )
          axlMsgPut("  Note: .brd file was not auto-saved.")

          when( interactive
            msg = strcat(
              if( overallOk then
                sprintf(nil "Production Package complete (%d file(s) generated):\n%s\n\n" length(allFiles) outDir)
              else
                sprintf(nil "Production Package finished with errors (%d error(s)):\n%s\n\n" length(allErrors) outDir)
              )
              buildString(summaryLines "\n")
            )
            when( allWarnings
              msg = strcat(msg sprintf(nil "\n\nWarnings: %d (see command window for details)" length(allWarnings)))
            )
            axlUIConfirm(msg (if overallOk then (if allWarnings then 'warn else nil) else 'error))
          )

          _abcRecordLastResult("production_package" overallOk
            ?outputDir outDir
            ?stem effPcbSn
            ?generatedFiles allFiles
            ?warnings allWarnings
            ?errors allErrors
            ?details list(nil
              'pcbSn effPcbSn
              'pcbaSn effPcbaSn
              'stopOnError (if stopOnError then t else nil)
              'steps stepSummaries
            )
          )
        )
      )
    )
  )
)

;-----------------------------------------------------------------------------
; Inline Modal Form Callback & Launcher
;-----------------------------------------------------------------------------

procedure( _abcProdPkgMainFormCB(fw)
  let( (fName pcbSn pcbaSn oDir startDir picked pcbCheck pcbaCheck dirCheck
        anyStep isRun errMsg)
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
        foreach( fName _abcProdPkgStepFields
          axlFormSetField(fw fName t)
        )
      )
      (fw->curField == "sel_none_btn"
        foreach( fName _abcProdPkgStepFields
          axlFormSetField(fw fName nil)
        )
      )
      (fw->curField == "save_btn" || fw->curField == "save_run_btn"
        isRun = (fw->curField == "save_run_btn")
        pcbSn  = _abcTrim(axlFormGetField(fw "pcb_sn"))
        pcbaSn = _abcTrim(axlFormGetField(fw "pcba_sn"))
        oDir   = _abcTrim(axlFormGetField(fw "output_dir"))

        pcbCheck = if( pcbSn == "" then
          list(t nil)
        else
          _abcValidateStem(_abcNormalizeBaseStem(pcbSn) ?allowDot t ?allowPercent t)
        )
        pcbaCheck = if( pcbaSn == "" then
          list(t nil)
        else
          _abcValidateStem(_abcNormalizeBaseStem(pcbaSn) ?allowDot t ?allowPercent t)
        )
        dirCheck = _abcValidateOutputDir(oDir)

        anyStep = nil
        foreach( fName _abcProdPkgStepFields
          when( axlFormGetField(fw fName)
            anyStep = t
          )
        )

        errMsg = cond(
          (!car(pcbCheck) sprintf(nil "PCB SN: %s" cadr(pcbCheck)))
          (!car(pcbaCheck) sprintf(nil "PCBA SN: %s" cadr(pcbaCheck)))
          (!car(dirCheck) cadr(dirCheck))
          (isRun && !anyStep "Select at least one pipeline step to run.")
          (t nil)
        )

        if( errMsg then
          axlUIConfirm(errMsg 'error)
        else
          fw->abcPcbSn           = pcbSn
          fw->abcPcbaSn          = pcbaSn
          fw->abcOutputDir       = oDir
          fw->abcStopOnError     = if( axlFormGetField(fw "stop_on_error") then t else nil )
          fw->abcRunPreflight    = if( axlFormGetField(fw "step_preflight") then t else nil )
          fw->abcRunNcLegend     = if( axlFormGetField(fw "step_nc_legend") then t else nil )
          fw->abcRunImpedance    = if( axlFormGetField(fw "step_impedance") then t else nil )
          fw->abcRunArtworkSetup = if( axlFormGetField(fw "step_artwork_setup") then t else nil )
          fw->abcRunArtworkGen   = if( axlFormGetField(fw "step_artwork_gen") then t else nil )
          fw->abcRunNcGen        = if( axlFormGetField(fw "step_nc_gen") then t else nil )
          fw->abcRunIpc356       = if( axlFormGetField(fw "step_ipc356") then t else nil )
          fw->abcRunPnp          = if( axlFormGetField(fw "step_pnp") then t else nil )
          fw->abcRunAssemblyPdf  = if( axlFormGetField(fw "step_assembly_pdf") then t else nil )
          fw->abcAction          = if( isRun then 'save_run else 'save )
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

procedure( _abcProdPkgShowMainForm()
  let( (design brdDir defaultPcbSn defaultPcbaSn defaultOutDir savedStop artPfx normPfx
        formSym fw fName action pcbSn pcbaSn oDir relOut stopErr
        rPre rLeg rImp rArtS rArtG rNc rIpc rPnp rPdf)
    design = axlDBGetDesign()
    if( !design then
      axlMsgPut("AB-Consult Production Package Error: no active design open.")
      axlUIConfirm("No active design open." 'error)
      _abcResetLastResult("production_package")
      _abcRecordLastResult("production_package" nil ?errors list("No active design open."))
      nil
    else
      brdDir = _abcGetBrdDir()
      defaultPcbSn = if( _abcHasSetting("package" "pcb_sn") then
        _abcTrim(_abcGetSetting("package" "pcb_sn" ""))
      else
        artPfx = _abcGetArtworkPrefix(design)
        if( artPfx then
          normPfx = _abcNormalizeBaseStem(artPfx)
          if( normPfx then normPfx else "" )
        else
          ""
        )
      )
      defaultPcbaSn = _abcTrim(_abcGetSetting("package" "pcba_sn" ""))
      defaultOutDir = _abcResolveToolOutputDir(nil "package" brdDir)
      savedStop = _abcGetBoolSetting("package" "stop_on_error" t)

      formSym = gensym('_abcProdPkgMainForm)
      set(formSym nil)
      fw = axlFormCreate(
        formSym
        list("abc_prod_pkg_main" _abcProdPkgMainFormDefn)
        '("center" "block" "msglines" 0)
        '_abcProdPkgMainFormCB
        t
        nil
      )
      if( !fw then
        nil
      else
        fw->abcAction = nil
        axlFormSetField(fw "pcb_sn" defaultPcbSn)
        axlFormSetField(fw "pcba_sn" defaultPcbaSn)
        axlFormSetField(fw "output_dir" defaultOutDir)
        axlFormSetField(fw "stop_on_error" savedStop)

        ; All steps unchecked by default on open
        foreach( fName _abcProdPkgStepFields
          axlFormSetField(fw fName nil)
        )

        axlFormDisplay(fw)
        axlUIWBlock(fw)

        action  = fw->abcAction
        pcbSn   = fw->abcPcbSn
        pcbaSn  = fw->abcPcbaSn
        oDir    = fw->abcOutputDir
        stopErr = fw->abcStopOnError
        rPre    = fw->abcRunPreflight
        rLeg    = fw->abcRunNcLegend
        rImp    = fw->abcRunImpedance
        rArtS   = fw->abcRunArtworkSetup
        rArtG   = fw->abcRunArtworkGen
        rNc     = fw->abcRunNcGen
        rIpc    = fw->abcRunIpc356
        rPnp    = fw->abcRunPnp
        rPdf    = fw->abcRunAssemblyPdf
        set(formSym nil)

        cond(
          (action == 'save || action == 'save_run
            relOut = _abcToRelativeOutputDir(oDir brdDir)
            _abcSetSectionSettings("package" list(
              list("pcb_sn" pcbSn)
              list("pcba_sn" pcbaSn)
              list("output_dir" relOut)
              list("stop_on_error" stopErr)
            ))
            if( action == 'save then
              axlMsgPut("AB-Consult Production Package: settings saved to ABC_SETTINGS (remember to save .brd).")
              t
            else
              abcProductionPackageRun(
                ?outputDir oDir
                ?pcbSn pcbSn
                ?pcbaSn pcbaSn
                ?stopOnError stopErr
                ?runPreflight rPre
                ?runNcLegend rLeg
                ?runImpedance rImp
                ?runArtworkSetup rArtS
                ?runArtworkGen rArtG
                ?runNcGen rNc
                ?runIpc356 rIpc
                ?runPnp rPnp
                ?runAssemblyPdf rPdf
                ?interactive t
              )
            )
          )
          (t nil)
        )
      )
    )
  )
)

;-----------------------------------------------------------------------------
; Interactive / CLI Command Entry Point
;-----------------------------------------------------------------------------

procedure( abcProductionPackageCmd(@rest args)
  let( (modeArg rest rawOut rawPcb rawPcba outDir pcbSn pcbaSn errMsg)
    cond(
      (null(args)
        _abcProdPkgShowMainForm()
      )
      (t
        modeArg = car(args)
        if( !_abcIsBatchModeArg(modeArg) then
          errMsg = sprintf(nil "Unknown argument %L (use no args for UI, or 'batch [<outputDir> [<pcbSn> [<pcbaSn>]]]')." modeArg)
          axlMsgPut("AB-Consult Production Package Error: %s" errMsg)
          _abcResetLastResult("production_package")
          _abcRecordLastResult("production_package" nil ?errors list(errMsg))
        else
          rest = cdr(args)
          if( length(rest) > 3 then
            errMsg = sprintf(nil "Too many arguments (%d given; expected batch [<outputDir> [<pcbSn> [<pcbaSn>]]])." length(rest))
            axlMsgPut("AB-Consult Production Package Error: %s" errMsg)
            _abcResetLastResult("production_package")
            _abcRecordLastResult("production_package" nil ?errors list(errMsg))
          else
            outDir = nil
            pcbSn = nil
            pcbaSn = nil
            when( rest
              rawOut = car(rest)
              when( rawOut != nil && _abcTrim(rawOut) != "-"
                outDir = _abcTrim(rawOut)
              )
            )
            when( cdr(rest)
              rawPcb = cadr(rest)
              when( rawPcb != nil && _abcTrim(rawPcb) != "-"
                pcbSn = _abcTrim(rawPcb)
              )
            )
            when( cddr(rest)
              rawPcba = caddr(rest)
              when( rawPcba != nil && _abcTrim(rawPcba) != "-"
                pcbaSn = _abcTrim(rawPcba)
              )
            )
            abcProductionPackageRun(
              ?outputDir outDir
              ?pcbSn pcbSn
              ?pcbaSn pcbaSn
              ?interactive nil
            )
          )
        )
      )
    )
  )
)

axlCmdRegister("abc_production_package" 'abcProductionPackageCmd ?cmdType "general")
