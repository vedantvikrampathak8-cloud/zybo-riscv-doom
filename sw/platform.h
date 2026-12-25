#pragma once
#include <stddef.h>
void uart_init(void);
void uart_putc(char c);
void fs_add_rom(const char *name, const void *data, size_t size);
