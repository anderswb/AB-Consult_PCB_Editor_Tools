;=============================================================================
; AB-Consult - Cadence PCB Editor 23.1 SKILL Package Entry Point
; Load from allegro.ilinit via:
;   load("<path_to_repo>/ab_consult_init.il")
;=============================================================================

procedure( _abConsultDetectRoot()
  let( (fn parts dir n)
    dir = nil
    when( boundp('piport) && piport
      fn = get_filename(piport)
      when( stringp(fn) && fn != ""
        parts = axlDMFileParts(fn)
        when( parts && stringp(car(parts)) && car(parts) != ""
          dir = axlOSSlash(car(parts))
        )
      )
    )
    unless( dir
      dir = axlOSSlash(getWorkingDir())
    )
    n = strlen(dir)
    while( n > 1 && substring(dir n 1) == "/" && !(n == 3 && substring(dir 2 2) == ":/")
      dir = substring(dir 1 (n - 1))
      n = strlen(dir)
    )
    dir
  )
)

procedure( _abConsultJoinPath(rootDir relPath)
  let( (r rel)
    r = axlOSSlash(rootDir)
    rel = axlOSSlash(relPath)
    while( strlen(rel) >= 1 && substring(rel 1 1) == "/"
      rel = if( strlen(rel) > 1 then substring(rel 2 (strlen(rel) - 1)) else "" )
    )
    cond(
      (r == "" rel)
      (r == "/" strcat("/" rel))
      (rexMatchp("/$" r) strcat(r rel))
      (t strcat(r "/" rel))
    )
  )
)

abConsultRoot = _abConsultDetectRoot()
abConsultToolFiles = list(
  "tools/abc_common.il"
  "tools/abc_preflight.il"
  "tools/abc_pnp_export.il"
  "tools/abc_artwork_setup.il"
  "tools/abc_impedance_control.il"
  "tools/abc_artwork_gen.il"
  "tools/abc_nc_gen.il"
  "tools/abc_nc_legend.il"
  "tools/abc_ipc356_gen.il"
  "tools/abc_assembly_pdf.il"
  "tools/abc_production_package.il"
  "tools/abc_assembly_check.il"
  "tools/abc_refdes_tune.il"
)

procedure( abConsultLoadAll()
  let( (allOk fullPath menuPath)
    allOk = t
    foreach( relPath abConsultToolFiles
      fullPath = _abConsultJoinPath(abConsultRoot relPath)
      if( isFile(fullPath) then
        unless( errset(load(fullPath) t)
          axlMsgPut("E- *Error* AB-Consult: failed to load tool file %s" fullPath)
          allOk = nil
        )
      else
        axlMsgPut("E- *Error* AB-Consult: missing tool file %s" fullPath)
        allOk = nil
      )
    )
    menuPath = _abConsultJoinPath(abConsultRoot "ab_consult_menu.il")
    if( isFile(menuPath) then
      unless( errset(load(menuPath) t)
        axlMsgPut("E- *Error* AB-Consult: failed to load menu file %s" menuPath)
        allOk = nil
      )
    else
      axlMsgPut("E- *Error* AB-Consult: missing menu file %s" menuPath)
      allOk = nil
    )
    allOk
  )
)

procedure( abConsultReloadCmd()
  let( (ok)
    ok = abConsultLoadAll()
    if( ok then
      when( isCallable('abConsultEnsureMenu)
        abConsultEnsureMenu()
      )
      axlMsgPut("AB-Consult: reloaded package files.")
      t
    else
      axlMsgPut("E- *Error* AB-Consult: reload failed.")
      nil
    )
  )
)

axlCmdRegister("abc_reload" 'abConsultReloadCmd ?cmdType "general")

abConsultLoadAll()
