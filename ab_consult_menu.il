;=============================================================================
; AB-Consult - PCB Editor Menu Integration
; Registers top-level "AB-Consult" -> "Output", "Tools", and "Developer" submenus.
;=============================================================================

_abConsultOutputMenuItems = '(
    ("Production Package..." "abc_production_package")
    (separator)
    ("Pre-Flight Check" "abc_preflight")
    (separator)
    ("Prepare Drill / Route Legend" "abc_nc_legend")
    ("Prepare Impedance Control Layers" "abc_impedance_control")
    ("Prepare Artwork Setup..." "abc_artwork_setup")
    (separator)
    ("Generate Artwork (Gerbers)..." "abc_artwork_gen")
    ("Generate Drill / Route..." "abc_nc_gen")
    ("Generate IPC-D-356A Netlist..." "abc_ipc356_gen")
    ("Generate Pick n Place..." "abc_pnp_export")
    ("Generate Assembly Drawing PDF..." "abc_assembly_pdf")
)

_abConsultToolsMenuItems = '(
    ("Assembly Drawing Check" "abc_assembly_check")
    ("RefDes Tune" "abc_refdes_tune")
)

_abConsultDevMenuItems = '(
    ("Print Settings" "abc_print_settings")
    ("Reset Settings" "abc_reset_settings")
    (separator)
    ("Reload Package" "abc_reload")
)

; Backward-compatible alias listing all registered AB-Consult menu commands
_abConsultMenuItems = append(
    _abConsultOutputMenuItems
    append(_abConsultToolsMenuItems _abConsultDevMenuItems)
)

_abConsultMenuList = append(
    list('(popup "AB-Consult"))
    append(
      append(list('(popup "Output")) append(_abConsultOutputMenuItems list('(end))))
      append(
        append(list('(popup "Tools")) append(_abConsultToolsMenuItems list('(end))))
        append(
          append(list('(popup "Developer")) append(_abConsultDevMenuItems list('(end))))
          list('(end))
        )
      )
    )
)

procedure( _abConsultCanEditMenu()
  let( (design symType anchorId)
    if( axlIsSymbolEditor() then
      nil
    else
      design = axlDBGetDesign()
      symType = if( design && isCallable('axlDesignType) then axlDesignType(nil) else nil )
      if( symType == "SYMBOL" then
        nil
      else
        anchorId = axlUIMenuFind(nil -1)
        fixp(anchorId)
      )
    )
  )
)

procedure( _abConsultEnsureSubmenuItems(items)
  let( (existingCmd entry label cmd bottomId)
    existingCmd = nil
    foreach( entry items
      when( !existingCmd && car(entry) != 'separator
        cmd = cadr(entry)
        when( stringp(cmd) && fixp(axlUIMenuFind(nil cmd))
          existingCmd = cmd
        )
      )
    )
    when( existingCmd
      foreach( entry items
        when( car(entry) != 'separator
          label = car(entry)
          cmd = cadr(entry)
          unless( fixp(axlUIMenuFind(nil cmd))
            bottomId = axlUIMenuFind(nil existingCmd 'bottom)
            when( fixp(bottomId)
              axlUIMenuInsert(bottomId label cmd)
            )
          )
        )
      )
      t
    )
  )
)

procedure( _abConsultFindTopMenuIndex()
  let( (tempBase tmpFile idx found depth p line trimmed)
    tempBase = if( isCallable('_abcTrim) then _abcTrim(getShellEnvVar("TEMP")) else getShellEnvVar("TEMP") )
    when( !stringp(tempBase) || tempBase == ""
      tempBase = getWorkingDir()
    )
    tmpFile = strcat(axlOSSlash(tempBase) "/abc_menu_scan_" symbolToString(gensym('m)) ".men")
    idx = nil
    found = 0
    depth = 0
    unwindProtect(
      progn(
        when( axlUIMenuDump(tmpFile) && isFile(tmpFile)
          p = infile(tmpFile)
          when( p
            unwindProtect(
              while( !idx && gets(line p)
                trimmed = if( isCallable('_abcTrim) then _abcTrim(line) else line )
                cond(
                  (trimmed == "BEGIN"
                    depth++
                  )
                  (trimmed == "END"
                    depth--
                  )
                  (depth == 1 && pcreMatchp("^POPUP\\s+\"" trimmed)
                    if( pcreMatchp("^POPUP\\s+\"AB-Consult\"" trimmed) then
                      idx = found
                    else
                      found++
                    )
                  )
                )
              )
              close(p)
            )
          )
        )
      )
      when( isFile(tmpFile)
        errset(deleteFile(tmpFile) nil)
      )
    )
    idx
  )
)

procedure( abConsultInsertMenu(@optional (forceRebuild nil))
  let( (hasOutput hasTools hasDev firstIdx topIdx oldId anchorId guard)
    if( !_abConsultCanEditMenu() then
      nil
    else
      hasOutput = _abConsultEnsureSubmenuItems(_abConsultOutputMenuItems)
      hasTools = _abConsultEnsureSubmenuItems(_abConsultToolsMenuItems)
      hasDev = _abConsultEnsureSubmenuItems(_abConsultDevMenuItems)
      cond(
        (!forceRebuild && hasOutput && hasTools && hasDev
          t
        )
        (forceRebuild || hasOutput || hasTools || hasDev
          ; Rebuild AB-Consult top-level popup in place so added/reordered submenus appear cleanly
          firstIdx = nil
          guard = 0
          topIdx = _abConsultFindTopMenuIndex()
          while( fixp(topIdx) && guard < 10
            unless( fixp(firstIdx)
              firstIdx = topIdx
            )
            oldId = axlUIMenuFind(nil topIdx)
            if( fixp(oldId) && axlUIMenuDelete(oldId) then
              guard++
              topIdx = _abConsultFindTopMenuIndex()
            else
              topIdx = nil
            )
          )
          anchorId = if( fixp(firstIdx) then axlUIMenuFind(nil firstIdx) else nil )
          unless( fixp(anchorId)
            anchorId = axlUIMenuFind(nil -1)
          )
          when( fixp(anchorId)
            if( axlUIMenuInsert(anchorId _abConsultMenuList) then t else nil )
          )
        )
        (t
          anchorId = axlUIMenuFind(nil -1)
          when( fixp(anchorId)
            if( axlUIMenuInsert(anchorId _abConsultMenuList) then t else nil )
          )
        )
      )
    )
  )
)

procedure( abConsultMenuTrigger(t_menufile)
  abConsultInsertMenu()
)

procedure( abConsultEnsureMenu()
  when( _abConsultCanEditMenu()
    abConsultInsertMenu(t)
  )
)

unless( boundp('_abConsultMenuTriggerSet) && _abConsultMenuTriggerSet
  axlTriggerSet('menu 'abConsultMenuTrigger)
  _abConsultMenuTriggerSet = t
)
