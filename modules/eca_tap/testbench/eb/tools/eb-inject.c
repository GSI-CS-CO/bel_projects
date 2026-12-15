/* eb-inject: write timing messages to the ECA event input with Etherbone.
 *
 * Builds the same traffic the tests need on hardware and in simulation:
 *   correct messages    8 words in one Etherbone cycle
 *   partial messages    fewer than 8 words in a cycle (-w)
 *   several messages    in one cycle (-m one) or one cycle per message (-m each)
 *   mixed messages      partial and full messages in one cycle (-p), e.g. -p 5,8: a 5-word partial,
 *                       then a full message, in the same cycle. The ECA counts words modulo 8 from the
 *                       start of the cycle, so it takes the 5 words plus the first 3 of the full
 *                       message as one (mixed) message and discards the remaining 5 at the cycle end
 *
 * usage: eb-inject [-n count] [-w words] [-m one|each] [-p w1,w2,...] [-a addr] [-q] <device> <event_id> <deadline_ns>
 *   device       e.g. udp/192.168.255.2
 *   event_id     64-bit event ID (hex with 0x or decimal)
 *   deadline_ns  64-bit deadline in ns (ECA time); message i uses deadline + i
 *   -n count     number of messages (default 1)
 *   -w words     words per message, 1..8 (default 8; <8 writes a partial message)
 *   -m mode      one: all messages in one cycle; each: one cycle per message (default each)
 *   -p pattern   comma-separated words per message (1..8 each), all in one cycle; replaces -n, -w, -m
 *   -a addr      ECA event input address (default 0x7FFFFFF0)
 *   -q           do not wait for the write responses (no read-back of the cycle status)
 * Words per message: event_hi event_lo param_hi param_lo reserved tef deadline_hi deadline_lo,
 * param = message index, tef = 0.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <inttypes.h>
#include <etherbone.h>

static const char *program;
static int stop;

static void done(eb_user_data_t user, eb_device_t dev, eb_operation_t op, eb_status_t status) {
  int nerr = 0;
  (void)user; (void)dev;
  stop = 1;
  if (status != EB_OK) {
    fprintf(stderr, "%s: etherbone cycle error: %s\n", program, eb_status(status));
    exit(1);
  }
  for (; op != EB_NULL; op = eb_operation_next(op))
    if (eb_operation_had_error(op)) nerr++;
  if (nerr) printf("%s: %d writes answered with ERR (ECA input full)\n", program, nerr);
}

static void usage(void) {
  fprintf(stderr, "usage: %s [-n count] [-w words] [-m one|each] [-p w1,w2,...] [-a addr] [-q] <device> <event_id> <deadline_ns>\n",
          program);
  exit(2);
}

int main(int argc, char **argv) {
  eb_socket_t socket;
  eb_device_t device;
  eb_cycle_t cycle = 0;
  eb_status_t status;
  int count = 1, words = 8, one_cycle = 0, quiet = 0, opt, i, w, total = 0;
  int pattern[64], npattern = 0;
  char *tok, *save;
  eb_address_t addr = 0x7FFFFFF0;
  uint64_t event, deadline;

  program = argv[0];
  while ((opt = getopt(argc, argv, "n:w:m:p:a:qh")) != -1) {
    switch (opt) {
    case 'n': count = atoi(optarg); break;
    case 'w': words = atoi(optarg); break;
    case 'm': one_cycle = !strcmp(optarg, "one"); break;
    case 'p':
      for (tok = strtok_r(optarg, ",", &save); tok; tok = strtok_r(0, ",", &save)) {
        if (npattern == (int)(sizeof(pattern) / sizeof(pattern[0]))) usage();
        pattern[npattern] = atoi(tok);
        if (pattern[npattern] < 1 || pattern[npattern] > 8) usage();
        npattern++;
      }
      if (!npattern) usage();
      break;
    case 'a': addr = strtoull(optarg, 0, 0); break;
    case 'q': quiet = 1; break;
    default: usage();
    }
  }
  if (argc - optind != 3 || words < 1 || words > 8 || count < 1) usage();
  event = strtoull(argv[optind + 1], 0, 0);
  deadline = strtoull(argv[optind + 2], 0, 0);

  if ((status = eb_socket_open(EB_ABI_CODE, 0, EB_ADDR32 | EB_DATA32, &socket)) != EB_OK) {
    fprintf(stderr, "%s: socket: %s\n", program, eb_status(status));
    return 1;
  }
  if ((status = eb_device_open(socket, argv[optind], EB_ADDR32 | EB_DATA32, 3, &device)) != EB_OK) {
    fprintf(stderr, "%s: device %s: %s\n", program, argv[optind], eb_status(status));
    return 1;
  }

  if (npattern) {      /* -p: all messages of the pattern in one cycle */
    count = npattern;
    one_cycle = 1;
  }
  for (i = 0; i < count; i++) {
    uint64_t dl = deadline + (uint64_t)i;
    if (npattern) words = pattern[i];
    total += words;
    uint32_t msg[8] = {(uint32_t)(event >> 32), (uint32_t)event, 0, (uint32_t)i, 0, 0,
                       (uint32_t)(dl >> 32), (uint32_t)dl};
    if (!cycle || !one_cycle) {
      stop = 0;
      if ((status = eb_cycle_open(device, 0, &done, &cycle)) != EB_OK) {
        fprintf(stderr, "%s: cycle: %s\n", program, eb_status(status));
        return 1;
      }
    }
    for (w = 0; w < words; w++)
      eb_cycle_write(cycle, addr, EB_DATA32 | EB_BIG_ENDIAN, msg[w]);
    if (!one_cycle || i == count - 1) {
      if (quiet) {
        eb_cycle_close_silently(cycle);
      } else {
        eb_cycle_close(cycle);
      }
      while (!stop) eb_socket_run(socket, -1);
    }
  }
  if (npattern) {
    printf("%s: wrote %d word(s) in one cycle, pattern", program, total);
    for (i = 0; i < npattern; i++) printf("%s%d", i ? "," : " ", pattern[i]);
    printf(" (the ECA input sees %d message(s), %s)\n", total / 8,
           total % 8 ? "and a partial at the cycle end" : "no partial");
  } else {
    printf("%s: wrote %d message(s) of %d word(s), %s\n", program, count, words,
           one_cycle ? "one cycle" : "one cycle per message");
  }
  eb_device_close(device);
  eb_socket_close(socket);
  return 0;
}
