Put the MASM 5.1 toolchain files here (not included in this project):

  masm.exe    (Macro Assembler 5.1)
  link.exe    (MS-DOS LINK 3.x)

Download a DOS assembly toolchain package (search "MASM 5.1DosBox")
and copy the two executables into this folder.

DOSBox usage (see docs/ARCHITECTURE.md section 2):
  mount c c:\Users\33588\Desktop\MEMOS-86
  path c:\tools\dos;%path%     <- works because the project root is mounted as C:\

Alternatives if MASM 5.1 is hard to find: TASM 2.x in masm-compatible mode.
