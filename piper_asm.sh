nasm -f elf64 piper.asm -o piper.o
ld -o piper_asm piper.o -nostdlib
